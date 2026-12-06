# Development environment, built into an account you already have.
#
#   AWS_PROFILE=my-dev make workload-apply ENV=development
#
# Same topology as infra, trimmed for cost: one NAT gateway, single-AZ
# databases, no deletion protection so the environment can be torn down.
#
# Optional, and worth setting once you know the id:
account_id = "121014832362"

environment = "development"
region      = "us-east-2"

vpc_cidr = "10.20.0.0/16"
az_count = 2

# Two tasks, not ten. Ten identical replicas of a placeholder image is
# production sizing applied to an environment that idles; two still exercises
# multi-task behaviour behind the load balancer, rolling deployments and the
# ALB health check, which is the point of having more than one.
#
# task_count is where the service starts, task_min_count is how far it may
# shrink, task_max_count is the ceiling. Equal floor and start means a fixed
# baseline; a lower floor lets it go quiet overnight.
task_count     = 2
task_min_count = 2
task_max_count = 10
task_cpu       = 512
task_memory    = 1024
container_port = 80

# Dev compute: Fargate. Nothing to patch and no idle instance cost when the
# account is quiet. One task stays on on-demand so the service never goes fully
# dark on a Spot reclaim; the other nine ride Spot at roughly 70 percent off.
compute_mode     = "fargate"
cpu_architecture = "ARM64"

fargate_on_demand_base   = 1
fargate_on_demand_weight = 0
fargate_spot_weight      = 1

databases = {
  primary = {
    db_name           = "appdb"
    instance_class    = "db.t4g.micro"
    allocated_storage = 20
    multi_az          = false
  }
  reporting = {
    db_name           = "reportingdb"
    instance_class    = "db.t4g.micro"
    allocated_storage = 20
    multi_az          = false
  }
}

db_deletion_protection     = false
db_skip_final_snapshot     = true
db_backup_retention_period = 7

# Performance Insights is not offered on db.t4g.micro or db.t4g.small.
db_performance_insights = false

# Single cache node, no replica, no snapshots. Losing it loses the cache
# contents, which is the correct trade in a dev environment.
enable_cache             = true
cache_node_type          = "cache.t4g.micro"
cache_shards             = 1
cache_replicas_per_shard = 0
cache_multi_az           = false
cache_snapshot_retention = 0

# Two brokers is the MSK minimum, giving replication factor 2 and min.insync 1.
# At roughly 70 USD a month this is the largest single line item here: set
# enable_kafka = false if the team is not using it yet.
enable_kafka               = true
kafka_broker_instance_type = "kafka.t3.small"
kafka_brokers_per_az       = 1
kafka_broker_volume_size   = 20

alb_deletion_protection = false
enable_bastion          = true

# One shared NAT gateway instead of one per AZ. Saves roughly 65 USD a month
# per AZ dropped, at the cost of a zonal single point of failure.
single_nat_gateway = true

# Interface endpoints bill per AZ per hour. Turn them off in a sandbox and let
# the traffic take the NAT gateway instead. Session Manager still reaches the
# bastion, it just goes out through NAT rather than staying on the VPC.
enable_interface_endpoints = false

# --- Bastion access --------------------------------------------------------

session_idle_timeout_minutes   = 30
session_max_duration_minutes   = 240
create_bastion_operator_policy = true
enable_bastion_patching        = true

# --- Alerting --------------------------------------------------------------

alert_emails = []

# Fewer, quieter alarms here: a dev environment is expected to be broken
# sometimes, and a pager that cries wolf in dev gets muted in production too.
alarm_evaluation_periods = 3

alarm_thresholds = {
  alb_target_5xx_count = 100
  app_error_count      = 200
  ecs_cpu_percent      = 90
  ecs_memory_percent   = 90
}

# Access logs on a dev load balancer are mostly noise, and this lets the
# environment be destroyed without emptying a bucket by hand first.
alb_access_logs_retention_days = 14
alb_access_logs_force_destroy  = true

# --- Cost guardrails -------------------------------------------------------
#
# Roughly 260 USD a month at these defaults. A dev environment drifting upwards
# is the most common way an account's bill doubles without anybody deciding to.
#
# A budget counts the whole account it is created in. With one account per
# environment that is exactly what you want, and no tag filter is needed:
# this budget is this environment's bill. Sharing an account is what would
# force a budget_tag_filter, and that is not the shape here.

enable_cost_guardrails    = true
monthly_budget_usd        = 350
budget_forecast_threshold = 90

enable_cost_anomaly_detection = true
anomaly_impact_threshold_usd  = 25
enable_billing_alarm          = false

# --- Account-wide settings ------------------------------------------------
#
# On, because this environment has an account to itself. Both are per-account
# rather than per-environment, so they would have to be off in one of the two
# if the environments shared an account. They do not.
#
# The session default in particular is worth having on: it means even a bare
# `aws ssm start-session`, one that names no document, is transcribed.

manage_ecs_account_settings     = true
manage_account_session_defaults = true

tags = {
  owner       = "platform-team"
  cost_center = "engineering"
}
