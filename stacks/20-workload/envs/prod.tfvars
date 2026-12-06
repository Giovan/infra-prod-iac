# UrbaniProd — the production environment in account 562974826616.
#
#   AWS_PROFILE=urbani-prod make workload-apply ENV=prod
#
# Production topology sized for traffic spikes: Fargate for instant scale-out,
# an on-demand base that survives Spot reclaims, and Spot above that for cost
# savings during bursts. Three AZs, Multi-AZ databases, one NAT gateway per AZ,
# deletion protection on everything that holds data.
#
# Fargate over EC2 reserved instances: the traffic pattern is spikey (high peaks
# at certain times of day, quiet otherwise). Fargate scales in ~30 seconds vs
# 2-5 minutes for EC2 instance launch, bills per-second with no idle waste, and
# needs no AMI patching. EC2 reserved wins only when fleet utilisation is steady
# and high — not this workload.

account_id = "562974826616"

environment = "prod"
project     = "urbaniprod"
region      = "us-east-2"

# 10.70/16 avoids the ranges already in use: 10.10/16 (infra-dev),
# 10.20/16 (development), 10.30/16 (QA), 10.40/16 (reserved).
# Peereable without renumbering.
vpc_cidr = "10.70.0.0/16"
az_count = 3

# --- ECS -------------------------------------------------------------------
#
# The platform service is the ALB's default target — it answers any hostname no
# app has claimed. The applications run in stacks/30-app, each in its own
# service with its own autoscaling.
#
# Sizing here is for the default target only. Each app sets its own counts.
task_count     = 2
task_min_count = 2
task_max_count = 10
task_cpu       = 512
task_memory    = 1024
container_port = 80

container_image = "public.ecr.aws/nginx/nginx:stable-alpine"

# Fargate: instant scale-out for traffic spikes, no instance management, no
# idle cost when quiet. ARM64 (Graviton) is ~20% cheaper than x86.
compute_mode     = "fargate"
cpu_architecture = "ARM64"

# On-demand base of 3: these tasks are always running and survive any Spot
# reclaim, guaranteeing baseline availability. Everything above rides Spot at
# ~70% off on-demand — this is where spike capacity comes from cheaply.
# Weight ratio 1:3 means roughly 25% on-demand, 75% Spot above the base.
fargate_on_demand_base   = 3
fargate_on_demand_weight = 1
fargate_spot_weight      = 3

# --- Databases -------------------------------------------------------------
#
# Standalone RDS instances are replaced by the Aurora cluster below. The
# module stays present (empty map) so references to its security group and
# outputs remain stable.

databases = {}

# --- Aurora PostgreSQL ----------------------------------------------------
#
# Provisioned Aurora cluster with I/O-optimised storage (aurora-iopt1): no
# per-IO charges, which suits the write-heavy transactional workload better
# than standard Aurora storage. Three instances spread across two AZs:
#
#   writer        db.r8g.2xlarge  us-east-2a  tier 0  — the primary writer
#   reader-medium db.t4g.medium   us-east-2b  tier 1  — lightweight reader
#   reader-large  db.t4g.large    us-east-2b  tier 2  — heavier reader
#
# Failover priority: the writer (r8g.2xlarge) has tier 0, so it is promoted
# first. Without this, a failover would promote the t4g.medium (the smallest
# instance) as the new writer.

enable_aurora          = true
aurora_database_name   = "urbani_app_database"
aurora_master_username = "postgres"
aurora_engine_version  = "16"
aurora_storage_type    = "aurora-iopt1"

aurora_instances = {
  writer = {
    instance_class    = "db.r8g.2xlarge"
    availability_zone = "us-east-2a"
    promotion_tier    = 0

    performance_insights_enabled = true
    monitoring_interval          = 60
  }

  reader-medium = {
    instance_class    = "db.t4g.medium"
    availability_zone = "us-east-2b"
    promotion_tier    = 1

    performance_insights_enabled = true
    monitoring_interval          = 60
  }

  reader-large = {
    instance_class    = "db.t4g.large"
    availability_zone = "us-east-2b"
    promotion_tier    = 2

    performance_insights_enabled = true
    monitoring_interval          = 60
  }
}

aurora_backup_retention_period = 7
aurora_deletion_protection     = true
aurora_skip_final_snapshot     = false

# --- Cache -----------------------------------------------------------------
#
# Valkey (Redis-compatible) with replicas across AZs for automatic failover.
# r7g.large gives 13 GiB memory per node — size up or add shards if the
# keyspace grows beyond that. Snapshots kept for 7 days.

enable_cache             = false
cache_node_type          = "cache.r7g.large"
cache_shards             = 1
cache_replicas_per_shard = 1
cache_multi_az           = true
cache_snapshot_retention = 7

# --- Kafka -----------------------------------------------------------------
#
# Off until an app actually produces or consumes. MSK is the single largest
# line item after the databases. Set enable_kafka = true when needed.

enable_kafka               = false
kafka_broker_instance_type = "kafka.t3.small"
kafka_brokers_per_az       = 1
kafka_broker_volume_size   = 100

# --- Load balancer and network --------------------------------------------
#
# Three ALBs, each an independent ingress point with its own security group,
# listeners and CloudWatch metrics. Apps set alb_name in their tfvars.
#
#   default    Platform service (nginx placeholder); also the fallback
#   core       Customer-facing apps: auth, main, support, info, recharges, wallet
#   services   Backend/internal: coupons, eventos, financial, notifications,
#              media-manager, gps, static, static-cdd, test-services
#   payments   Payment processing: payments, cash-payments, oxxo, rpm, seven,
#              six, stp
#
# In Cloudflare, each ALB gets its own set of CNAME records pointing to its
# DNS name. Each app stack prints the correct target in cloudflare_records.

additional_albs = {
  core = {
    target_port            = 8080
    additional_target_ports = [3000]
    health_check_path      = "/healthz"
  }
  services = {
    target_port            = 8080
    additional_target_ports = [3000]
    health_check_path      = "/healthz"
  }
  payments = {
    target_port            = 8080
    additional_target_ports = []
    health_check_path      = "/healthz"
  }
}

alb_deletion_protection = true
enable_bastion          = true

# One NAT gateway per AZ: a zonal failure does not take down outbound traffic
# in the surviving AZs. Worth the ~65 USD/month per AZ in production.
single_nat_gateway = false

# Interface endpoints: Secrets Manager stays inside the VPC. Add ecr.api and
# ecr.dkr if image pull latency through NAT becomes a concern (~15 USD/month
# per endpoint per AZ in us-east-2).
enable_interface_endpoints  = true
interface_endpoint_services = ["secretsmanager"]

secretsmanager_endpoint_account_perimeter = true

# --- Domain, TLS and Cloudflare -------------------------------------------
#
# Cloudflare handles DNS. The ALB gets a wildcard ACM certificate for HTTPS.
# Two-apply flow: first apply requests it and prints validation CNAMEs for
# Cloudflare; second apply (after CNAMEs exist) attaches the certificate.

create_certificate                     = true
certificate_domain_name                = "*.urbani.io"
certificate_validation_records_created = false # flip to true after creating the CNAMEs in Cloudflare

# Restrict ALB ingress to Cloudflare IPs only — nobody can bypass the WAF by
# hitting the ALB directly. Requires all hostnames to be proxied (orange cloud).
alb_ingress_preset = "cloudflare"

# us-east-2 is a pre-August-2022 region, so ALB log delivery uses the
# per-region ELB account.
alb_log_delivery_use_elb_account = true

# --- Bastion access --------------------------------------------------------

session_idle_timeout_minutes   = 15
session_max_duration_minutes   = 120
create_bastion_operator_policy = true
enable_bastion_patching        = true
bastion_patch_schedule         = "cron(0 3 ? * SUN *)"

# --- Alerting --------------------------------------------------------------
#
# FILL THIS IN BEFORE THE FIRST APPLY. Every alarm, budget threshold and cost
# anomaly fires here. Each address gets a confirmation email a human must click.

alert_emails = ["equipo-infraestructura@urbani.com.mx"]

# Production: tight thresholds, two evaluation periods (10 minutes).
alarm_evaluation_periods = 2

alarm_thresholds = {
  alb_target_5xx_count = 25
  app_error_count      = 50
  ecs_cpu_percent      = 80
  ecs_memory_percent   = 85
}

# Container Insights: on in production for per-task CPU, memory and network
# visibility. Costs ~0.30 USD per custom metric per month per cluster.
container_insights = true

# Service Connect: app-to-app calls stay inside the VPC instead of going
# through NAT and Cloudflare.
enable_service_connect = true

# Access logs: 90-day retention with IA transition at 30 days.
log_retention_days             = 30
alb_access_logs_retention_days = 90
alb_access_logs_force_destroy  = false

# VPC flow logs: capture everything in production for incident investigation.
flow_logs_traffic_type             = "ALL"
flow_logs_max_aggregation_interval = 60

# --- Cost guardrails -------------------------------------------------------
#
# Estimate: ~1,400-1,800 USD/month baseline (3-AZ Fargate, 2x r7g.large RDS
# Multi-AZ, r7g.large Valkey with replica, NAT gateways, 4 ALBs). Spikes add
# Fargate Spot cost which scales linearly. Budget set above baseline.

enable_cost_guardrails    = true
monthly_budget_usd        = 2500
budget_forecast_threshold = 90

enable_cost_anomaly_detection = true
anomaly_impact_threshold_usd  = 100

# Member account of an organization: the billing metric is not published here.
enable_billing_alarm = false

enable_budget_action            = false
budget_action_roles             = []
budget_action_threshold_percent = 100
budget_action_approval_model    = "MANUAL"

# --- Workload key ----------------------------------------------------------
#
# Use the existing CMK rather than creating a new one. This stack applies the
# workload key policy (kms.tf) to it so all services have the grants they need.
kms_key_arn = "arn:aws:kms:us-east-2:562974826616:key/ccfb46ef-6d7b-4cbc-9674-fa524a805c6d"

# Production: keep kms_operator_permission_sets empty so credentials stay on
# the bastion and are not readable from a laptop. Add permission sets only
# after deliberate review.
kms_operator_permission_sets = []

# --- Human access ----------------------------------------------------------

create_developer_policy = true
developer_may_exec      = false # production: no shell access to running tasks
developer_may_deploy    = false # production: deploy through CI only

enable_github_oidc = true

# Set these once you know the organization. Every deploy role's trust policy
# is pinned to it.
github_organization    = null
github_organization_id = null

# --- Account-wide settings ------------------------------------------------

manage_ecs_account_settings     = true
manage_account_session_defaults = true

# ECS Action Logs: scheduler's own account of each deployment.
enable_ecs_action_logs = true

# --- Route 53 DNS failover ------------------------------------------------
#
# A warm-standby hosted zone for urbani.io in Route 53. If Cloudflare goes
# down, change the registrar's NS to the ones in `make workload-output`
# (route53_failover.name_servers) and set alb_ingress_preset = "internet".
#
# The zone costs $0.50/month. The records are alias A records pointing at the
# same ALBs the Cloudflare CNAMEs do, with zero query cost while idle.
#
# Add every app hostname here, mapped to the ALB it lives on. Keep this in
# sync with stacks/50-dns and each app's host_headers.

enable_route53_failover = true
route53_failover_zone   = "urbani.io"

route53_failover_records = {
  # core ALB apps
  "auth-prod.urbani.io"       = "core"
  "main-prod.urbani.io"       = "core"
  "support-prod.urbani.io"    = "core"
  "info-prod.urbani.io"       = "core"
  "recharges-prod.urbani.io"  = "core"
  "wallet-prod.urbani.io"     = "core"

  # services ALB apps
  "coupons-prod.urbani.io"       = "services"
  "eventos-prod.urbani.io"       = "services"
  "financial-prod.urbani.io"     = "services"
  "push-prod.urbani.io"          = "services"
  "media-prod.urbani.io"         = "services"
  "gps-prod.urbani.io"           = "services"
  "static-prod.urbani.io"        = "services"
  "static-cdd-prod.urbani.io"    = "services"
  "test-services-prod.urbani.io" = "services"

  # payments ALB apps
  "payments-prod.urbani.io"      = "payments"
  "cash-payments-prod.urbani.io" = "payments"
  "oxxo-prod.urbani.io"          = "payments"
  "rpm-prod.urbani.io"           = "payments"
  "seven-prod.urbani.io"         = "payments"
  "six-prod.urbani.io"           = "payments"
  "stp-prod.urbani.io"           = "payments"
}

# --- Honeypot ----------------------------------------------------------------
#
# Three-layer deception: WAF tarpit returns fake pages for known attack paths
# (wp-admin, .env, phpMyAdmin, etc.), a VPC canary instance alarms on any
# internal scan, and a canary secret in Secrets Manager fires if anyone reads
# it. Combined cost ~10 USD/month.

enable_honeypot = true

tags = {
  owner       = "platform-team"
  cost_center = "engineering"
  account     = "urbani-prod"
}
