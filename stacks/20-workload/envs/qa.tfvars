# UrbaniQA — the QA environment, alone in account 701179923456.
#
#   AWS_PROFILE=urbani-qa make workload-apply ENV=qa
#
# Production topology at QA sizing: the same three-tier VPC, the primary
# Postgres instance, the same cache and broker, all shrunk to the smallest
# instance class that still behaves like the real thing. A QA environment that
# differs in shape from production tests something other than production.
#
# What is deliberately not the same: no Multi-AZ, no deletion protection, one
# NAT gateway instead of three, and final snapshots skipped — this environment
# is meant to be destroyed and rebuilt.

# The guard, not decoration. With this set the plan fails before creating
# anything if the credentials resolve to some other account, which is the
# cheapest possible insurance against building QA into production.
account_id = "701179923456"

environment = "qa"
region      = "us-east-2"

# 10.30/16 keeps QA clear of the ranges already in use elsewhere at Urbani
# (10.10/16 and 10.20/16), so this VPC can be peered or attached to a transit
# gateway later without renumbering anything.
vpc_cidr = "10.30.0.0/16"
az_count = 2

# --- ECS -------------------------------------------------------------------
#
# This service is the load balancer's default target: it answers any hostname
# no app has claimed, with the placeholder image below. The applications run
# in stacks/30-app, each in its own service, so nothing here has to exercise
# rolling deployments any more. One task keeps the default target group
# healthy, and that is all it is for.
#
# task_count is where the service starts, task_min_count how far autoscaling
# may shrink it, task_max_count the ceiling — and the cost ceiling, since the
# ecs-at-autoscaling-ceiling alarm fires when the service sits there.
task_count     = 1
task_min_count = 1
task_max_count = 6
task_cpu       = 512
task_memory    = 1024
container_port = 80

# The placeholder image the template ships. Point this at the QA tag in your
# own ECR repository — the task execution role already has pull permission:
#   container_image = "701179923456.dkr.ecr.us-east-2.amazonaws.com/<repo>:qa"
container_image = "public.ecr.aws/nginx/nginx:stable-alpine"

# Fargate, because a QA environment idles: nothing to patch, and no instance
# billing when nobody is testing. Spot only, at roughly 70% off on-demand: a
# reclaim costs this placeholder nothing anyone would notice, and the apps
# make the same choice in their own tfvars. Set fargate_on_demand_base = 1 to
# pin a task to on-demand again.
compute_mode     = "fargate"
cpu_architecture = "ARM64"

fargate_on_demand_base   = 0
fargate_on_demand_weight = 0
fargate_spot_weight      = 1

# --- Databases -------------------------------------------------------------

# master_username is pinned here and must stay pinned. The project default is
# now "postgres", but RDS has no API to rename a master user — create-db-instance
# takes --master-username and modify-db-instance does not — so Terraform can only
# express a change to it as a REPLACEMENT of the instance, destroying the data.
# This one was built as dbadmin. New environments get postgres from the default
# in stacks/20-workload/variables.tf; it keeps the name it was born with.
databases = {
  primary = {
    db_name         = "appdb"
    master_username = "dbadmin"

    # These four are recorded from the live instance rather than chosen here.
    # Everything about this instance was resized by hand around the production
    # data import, and an apply that disagrees with reality either restarts the
    # database or fails outright:
    #
    #   instance_class        a change restarts the instance. Raised to
    #                         db.m8g.xlarge for the first import, then
    #                         db.t4g.large. Raised by hand again for the
    #                         second, larger import (briefly db.r8g.8xlarge)
    #                         and kept at db.t4g.xlarge on purpose, recorded
    #                         here 2026-10-15. A resize to db.t4g.medium was
    #                         refused on 2026-09-29 with
    #                         InsufficientDBInstanceCapacity; that is a retry,
    #                         not a fault in the config.
    #   allocated_storage     RDS cannot shrink storage, ever. The provider
    #                         tolerates a live value ABOVE this one while
    #                         max_allocated_storage is set, which is how
    #                         autoscaling works — but keeping it truthful is
    #                         what stops someone reading 20 and believing it.
    #                         500 GiB since the second import, which also puts
    #                         gp3 on its 12000 IOPS / 500 MiB/s baseline.
    #   max_allocated_storage no such tolerance: a configured value below the
    #                         live one is a real diff, and RDS rejects a
    #                         maximum under the current allocation. 700 since
    #                         the second import; the old 300 here would fail
    #                         every workload apply.
    #
    # Lowering instance_class is a deliberate change: make the edit, read the
    # plan, accept the restart. Setting db_apply_immediately = true makes the
    # restart happen at apply rather than in the Sunday maintenance window.
    instance_class        = "db.t4g.xlarge"
    allocated_storage     = 500
    max_allocated_storage = 700

    # Also read off the live instance. These were changed in the console during
    # the import: Performance Insights is on because db.t4g.large supports it
    # (micro and small cannot have it at all). Enhanced Monitoring is off,
    # which is backwards for a database this size — turn it back on
    # deliberately when the import work is finished.
    backup_window                = "08:00-09:00"
    maintenance_window           = "sun:09:30-sun:10:30"
    monitoring_interval          = 0
    performance_insights_enabled = true

    # aws/rds, not the workload CMK: Performance Insights was switched on in the
    # console, which uses the managed key by default, and RDS rejects changing a
    # PI key in place. Moving it to the CMK means disabling PI, applying, then
    # enabling it again with the key named — worth doing on purpose, not as a
    # side effect of an unrelated apply.
    performance_insights_kms_key_id = "arn:aws:kms:us-east-2:701179923456:key/c3f880f2-5102-477b-bf3f-cf29a6c7cf48"

    multi_az = false
  }

  # reporting (db.t4g.micro, reportingdb) was removed on 2026-09-29: no app
  # named it, nobody connected to it, and it cost about 15 USD a month. An
  # environment that wants the production split adds it back as one more key.
}

# QA gets torn down on purpose, so nothing here may refuse to be destroyed.
db_deletion_protection = false
db_skip_final_snapshot = true

# Seven days is not for disaster recovery — it is so a test run that corrupts
# the data can be point-in-time restored to just before it, rather than
# reseeded from scratch.
db_backup_retention_period = 7

# Performance Insights is not offered on db.t4g.micro or db.t4g.small.
db_performance_insights = false

# --- Cache -----------------------------------------------------------------
#
# One node, no replica, no snapshots. Losing the cache loses its contents,
# which is the correct trade here: QA should survive a cold cache anyway.

enable_cache             = true
cache_node_type          = "cache.t4g.micro"
cache_shards             = 1
cache_replicas_per_shard = 0
cache_multi_az           = false
cache_snapshot_retention = 0

# --- Kafka -----------------------------------------------------------------
#
# Two brokers is the MSK minimum: replication factor 2, min.insync 1.
#
# At roughly 70 USD a month this is the largest single line in this file — more
# than the two databases and the cache together. Set enable_kafka = false until
# something in QA actually produces or consumes; everything else here keeps
# working without it.

enable_kafka               = false # cluster removed by hand on 2026-09-14 to save ~$150/mo; set true to rebuild it
kafka_broker_instance_type = "kafka.t3.small"
kafka_brokers_per_az       = 1
kafka_broker_volume_size   = 20

# --- Load balancer and network --------------------------------------------

alb_deletion_protection = false
enable_bastion          = true

# One shared NAT gateway rather than one per AZ. Saves roughly 65 USD a month
# per AZ dropped, at the cost of a zonal single point of failure — acceptable
# where an outage costs a rerun rather than revenue.
single_nat_gateway = true

# Interface endpoints bill per AZ per hour — roughly 7.30 USD per AZ per month
# each in us-east-2, so the module's full set of seven across two AZs is about
# 100 USD a month. That is most of a QA bill for convenience.
#
# On, but for one service only. Secrets Manager is the endpoint with a security
# argument rather than a cost one: it is the path the database credentials
# travel when the ECS agent resolves them at task start and when an engineer
# reads one from the bastion. Without the endpoint that material leaves the VPC
# through the NAT gateway to the public endpoint — still TLS, but out and back.
#
# About 15 USD a month for two AZs. Everything else — ECR pulls, CloudWatch
# Logs, Session Manager — keeps using NAT as before.
enable_interface_endpoints  = true
interface_endpoint_services = ["secretsmanager"]

# Stops anything in this VPC using our own endpoint to reach a secret in an
# account we do not control. See stacks/20-workload/endpoints.tf.
secretsmanager_endpoint_account_perimeter = true

# --- Domain, TLS and Cloudflare -------------------------------------------
#
# Hostnames look like auth-qa.urbani.io, so the certificate is a wildcard on
# the apex. Two applies: this one requests the certificate and prints the
# validation CNAMEs in `cloudflare_records`; create them in Cloudflare as
# DNS-only, flip certificate_validation_records_created to true, apply again,
# and the load balancer moves to HTTPS. Then re-apply each app.
#
# A wildcard on the apex means this QA account holds a certificate valid for
# every urbani.io hostname, production's included. If that is more than QA
# should hold, use "*-qa.urbani.io" and hostnames like auth-qa.urbani.io.

create_certificate                     = true
certificate_domain_name                = "*.urbani.io"
certificate_validation_records_created = true

# "internet" until every hostname is proxied through Cloudflare; then
# "cloudflare", so nobody can bypass the WAF by hitting the load balancer
# directly. Switching it while a hostname is still DNS-only breaks that
# hostname, so do the DNS first.
alb_ingress_preset = "cloudflare"
# alb_ingress_preset = "internet"

# --- Bastion access --------------------------------------------------------
#
# Every session is transcribed to CloudWatch whichever document is used, and
# the operator policy refuses any document that is not one of the logged ones.
# Attach the bastion_access.operator_policy output to the role QA engineers
# assume; it is what lets them run `make tunnel` without any standing access.

session_idle_timeout_minutes   = 30
session_max_duration_minutes   = 240
create_bastion_operator_policy = true
enable_bastion_patching        = true

# --- Alerting --------------------------------------------------------------
#
# FILL THIS IN BEFORE THE FIRST APPLY. Empty means every alarm, budget
# threshold and cost anomaly below fires into a topic with no subscribers —
# they are all created, and nobody hears any of them. AWS emails each address
# a confirmation link that a human has to click; until that click, Terraform
# still reports the subscription as created.

alert_emails = ["equipo-infraestructura@urbani.com.mx"]

# A QA environment is expected to be broken sometimes. Three periods and
# loose thresholds, because a pager that cries wolf in QA gets muted in
# production too.
alarm_evaluation_periods = 3

alarm_thresholds = {
  alb_target_5xx_count = 100
  app_error_count      = 200
  ecs_cpu_percent      = 90
  ecs_memory_percent   = 90
}

# Container Insights publishes around thirty custom metrics per cluster at
# about 0.30 USD each a month, and every app here has its own cluster: across
# thirteen clusters it was the largest part of the CloudWatch line. Off in QA
# since 2026-09-29. The task-count alarms switch to the target groups'
# HealthyHostCount, which says the same thing for a load-balanced service;
# what goes is the per-task CPU, memory and network view in the console. The
# apps follow this setting unless a tfvars sets container_insights itself.
container_insights = false

# App-to-app calls inside the VPC: http://recharges instead of
# https://recharges-qa.urbani.io through the NAT gateway and Cloudflare, which
# answered payments with a 403 at the edge on 2026-10-08. Free; the proxy
# shares each task's 512 CPU / 1024 MiB. Rollout order is in
# stacks/30-app/README.md, "Calling another app".
enable_service_connect = true

# Access logs on a QA load balancer are mostly noise, and force_destroy lets
# the environment be torn down without emptying a bucket by hand first.
#
# Retention is not a cost lever. CloudWatch Logs bills ingestion at about
# 0.50 USD per GB and storage at about 0.03 USD per GB-month, so cutting
# retention from 30 days to 3 saves cents while throwing away the bastion and
# ECS Exec transcripts and the app logs an incident is investigated from.
# Fourteen days keeps two weeks of evidence for the same money. To cut the
# CloudWatch line, cut what is ingested: see the flow-log settings below.
# log_retention_days drives the flow-log, container, exec, Postgres and
# bastion log groups.
log_retention_days             = 14
alb_access_logs_retention_days = 14
alb_access_logs_force_destroy  = true

# VPC flow logs are the bulkiest CloudWatch Logs producer, and this is where
# the ingestion saving is. For QA, capture only REJECT flows (drops the large
# volume of accepted-traffic records) at a 600s aggregation window (~10x fewer
# records than 60s). Set traffic_type = "ALL" and interval = 60 again if you
# need full flow visibility for an investigation; changing either replaces
# the flow log, with a gap of a few seconds.
flow_logs_traffic_type             = "REJECT"
flow_logs_max_aggregation_interval = 600

# --- Cost guardrails -------------------------------------------------------
#
# Roughly 200-230 USD a month at these settings; the budget sits above that so
# it flags a departure rather than the baseline. A QA environment drifting
# upwards is the most common way an account's bill doubles without anybody
# deciding to.
#
# This budget counts the whole account. That is exactly right while QA is the
# only environment in it, and needs no tag filter. Adding a second environment
# here is what would force budget_tag_filter — see "Adding a second QA
# environment" in the README.
#
# On a brand new account, Cost Explorer can take up to 24 hours to initialise.
# If the first apply fails on aws_ce_anomaly_monitor, that is why: nothing is
# wrong with the config, run it again tomorrow or set
# enable_cost_anomaly_detection = false for the first pass.

enable_cost_guardrails    = true
monthly_budget_usd        = 350
budget_forecast_threshold = 90

enable_cost_anomaly_detection = true
anomaly_impact_threshold_usd  = 25

# Only meaningful in the account that pays the bill. If UrbaniQA is a member
# account of an Urbani organization, the AWS/Billing metric is never published
# here and the alarm would sit at INSUFFICIENT_DATA forever. The budget and the
# anomaly monitor above do work in a member account.
enable_billing_alarm = false

# The spend brake: attaches a deny policy to these roles when the budget is
# hit, which is the only guardrail here that refuses spend rather than
# reporting it. Name the role your CI uses to deploy into QA and it becomes a
# real ceiling instead of an email.
enable_budget_action            = false
budget_action_roles             = []
budget_action_threshold_percent = 100
budget_action_approval_model    = "MANUAL"

# --- Workload key policy ---------------------------------------------------
#
# The key policy is a second authorisation layer, independent of IAM: a role
# uses the key only if it is one of this repo's roles (matched by name), or an
# AWS service building infrastructure, or listed here. An over-broad IAM policy
# on some other role cannot read a database credential on its own.
#
# The two Identity Center permission sets stacks/45-identity creates. Listing
# them is what makes ECS Exec work from a laptop — the exec channel is
# encrypted with this key — and it also means either set can run the
# `read_password` command `make connect` prints from anywhere, not only on the
# bastion. In QA that is the intended trade. For an account holding production
# data, leave this empty and read through the bastion.
#
# AdministratorAccess is the predefined set the account was bootstrapped with
# (profile urbani-qa). Keeping it listed means the person running Terraform
# can also use ECS Exec and read a credential from their laptop before
# stacks/45-identity exists. Drop it once UrbaniQA-Admin is assigned and
# working, or keep it if organisation administrators should have the same.
kms_operator_permission_sets = ["UrbaniQA-Admin", "UrbaniQA-Developer", "AdministratorAccess"]

# Roles outside Identity Center, exact ARNs or ArnLike patterns. Rarely needed.
# kms_operator_principal_arns = []

# Administration stays with the account root until you know exactly which role
# runs Terraform. Then name it, plus a break-glass role, and root is out too.
# A permission-set role's full ARN carries a random suffix; read it with
# `aws iam list-roles --path-prefix /aws-reserved/` once it exists.
#
# kms_administrator_arns = [
#   "arn:aws:iam::701179923456:role/aws-reserved/sso.amazonaws.com/us-east-2/AWSReservedSSO_UrbaniQA-Admin_<suffix>",
#   "arn:aws:iam::701179923456:role/break-glass",
# ]

# --- Who gets in ------------------------------------------------------------
#
# No IAM users, no access keys — the workload SCP forbids creating either.
# Humans come through Identity Center (stacks/45-identity, from the management
# account); the policy their developer set attaches is created here. CI comes
# through GitHub OIDC: a workflow trades a GitHub-signed token for an hour of a
# per-app deploy role, and nothing is stored anywhere.

create_developer_policy = true
developer_may_exec      = true
developer_may_deploy    = true

enable_github_oidc = true

# The organization that owns the application repositories, as it appears in
# github.com/<organization>. Leave null until you know it: the provider is
# created either way, and an app that asks for a deploy role fails its plan
# with a message pointing here. The numeric id pins the trust to this
# organization even if the name is ever released and re-registered:
#   gh api orgs/<organization> --jq .id
github_organization    = null
github_organization_id = null

# --- Account-wide settings ------------------------------------------------
#
# Both are per-account rather than per-environment, and are on because QA is
# the only environment in this account. A second environment added here must
# set both to false, or the two state files fight over them on every apply.
#
# The session default is the one worth having: it means even a bare
# `aws ssm start-session` that names no document is transcribed.

manage_ecs_account_settings     = true
manage_account_session_defaults = true

tags = {
  owner       = "platform-team"
  cost_center = "engineering"
  account     = "urbani-qa"
}
