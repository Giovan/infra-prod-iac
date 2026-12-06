# Production environment, built into an account you already have.
#
# Credentials decide which account this lands in. Export the profile for the
# target account and apply; nothing here needs to know its id:
#
#   AWS_PROFILE=my-prod make workload-apply ENV=infra
#
# Setting account_id is optional and worth doing anyway — the plan then fails
# before creating anything if the credentials resolve somewhere unexpected,
# which is cheap insurance against building production into the wrong account:
#
account_id = "947185446573"

environment = "infra-dev"
region      = "us-east-2"

# Distinct, non-overlapping range so this can be peered or attached to a
# transit gateway later without renumbering. Non-overlapping matters even
# within one account, as soon as there is a second VPC.
vpc_cidr = "10.10.0.0/16"
az_count = 3

# Ten tasks behind one load balancer, with headroom for bursts.
#
# task_count is the count at creation, task_min_count the floor autoscaling
# may not go below, task_max_count the ceiling. Ten is a baseline, not a
# measurement: load-test before trusting it, and see docs/SCALING.md. Leaving
# the floor equal to the count keeps capacity flat and predictable, which is
# usually the right call in production.
task_count     = 10
task_min_count = 10
task_max_count = 30
task_cpu       = 512
task_memory    = 1024
container_port = 80

# Production compute: Graviton instances behind an ECS capacity provider.
# One on-demand instance is the floor that survives a Spot reclaim; everything
# above it is Spot, which is where the saving against Fargate actually comes
# from. On-demand EC2 alone is roughly break-even with Fargate at this size.
compute_mode     = "ec2"
cpu_architecture = "ARM64"

ec2_instance_types                  = ["m7g.large", "m6g.large", "r7g.large"]
ec2_min_size                        = 3
ec2_max_size                        = 12
ec2_on_demand_base_capacity         = 1
ec2_on_demand_percentage_above_base = 0

# Below 100 so a rolling deployment has somewhere to put the new tasks without
# first waiting for another instance to boot.
ec2_target_capacity = 90

databases = {
  primary = {
    db_name        = "appdb"
    instance_class = "db.t4g.medium"
    multi_az       = true
  }
  reporting = {
    db_name        = "reportingdb"
    instance_class = "db.t4g.medium"
    multi_az       = true
  }
}

db_deletion_protection     = true
db_skip_final_snapshot     = false
db_backup_retention_period = 30

# Valkey with a replica per shard, failing over across AZs. One shard today;
# see docs/SCALING.md for when to add more.
enable_cache             = true
cache_node_type          = "cache.m7g.large"
cache_shards             = 1
cache_replicas_per_shard = 1
cache_multi_az           = true
cache_snapshot_retention = 7

# Three brokers, one per AZ, giving replication factor 3 and min.insync 2:
# survives losing a broker without either data loss or blocked producers.
enable_kafka               = true
kafka_broker_instance_type = "kafka.t3.small"
kafka_brokers_per_az       = 1
kafka_broker_volume_size   = 100

alb_deletion_protection = true
enable_bastion          = true
single_nat_gateway      = false

# --- Bastion access --------------------------------------------------------
#
# Sessions are logged whichever document is used, and the operator policy this
# creates refuses any document that is not one of the logged ones. Attach
# bastion_access.operator_policy to the role your team assumes.

session_idle_timeout_minutes   = 15
session_max_duration_minutes   = 120
create_bastion_operator_policy = true
enable_bastion_patching        = true
bastion_patch_schedule         = "cron(0 3 ? * SUN *)"

# --- Alerting --------------------------------------------------------------
#
# Fill this in. Everything below routes here, and an empty list means the
# alarms fire into a topic with no subscribers. Each address gets a
# confirmation email that somebody has to click.

alert_emails = []

# --- Cost guardrails -------------------------------------------------------
#
# Roughly 735 USD a month at these defaults, per the cost table in the README.
# The budget is set above that so it flags a departure rather than the baseline.
# The forecast threshold is the one that arrives in time to do something.

enable_cost_guardrails    = true
monthly_budget_usd        = 950
budget_forecast_threshold = 100

enable_cost_anomaly_detection = true
anomaly_impact_threshold_usd  = 50

# Only meaningful in the account that pays the bill. In a member account of an
# organization the metric is never published.
enable_billing_alarm = false

# The spend brake: attaches a deny policy to these roles when the budget is
# hit. MANUAL means it asks rather than acts. Name the roles your deployments
# use and it becomes a real ceiling instead of an email.
enable_budget_action            = false
budget_action_roles             = []
budget_action_threshold_percent = 100
budget_action_approval_model    = "MANUAL"

# --- Account-wide settings ------------------------------------------------
#
# On, because this environment has an account to itself.

manage_ecs_account_settings     = true
manage_account_session_defaults = true

tags = {
  owner       = "platform-team"
  cost_center = "infrastructure"
}
