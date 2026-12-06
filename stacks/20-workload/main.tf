locals {
  name_prefix = "${var.project}-${var.environment}"

  # The account actually being built into. var.account_id is optional, so
  # anything that needs the id in an ARN reads this instead.
  account_id = coalesce(var.account_id, data.aws_caller_identity.current.account_id)

  common_tags = merge(var.tags, {
    project     = var.project
    environment = var.environment
    managed_by  = "terraform"
    stack       = "20-workload"
  })

  # Every database exposes its host, port, name and username as plain env vars,
  # and its password as a Secrets Manager reference resolved by the ECS agent at
  # task start. The password never passes through Terraform state or the task
  # definition JSON.
  db_environment = merge([
    for key, db in module.databases.instances : {
      "${upper(replace(key, "-", "_"))}_DB_HOST" = db.address
      "${upper(replace(key, "-", "_"))}_DB_PORT" = tostring(db.port)
      "${upper(replace(key, "-", "_"))}_DB_NAME" = db.db_name
      "${upper(replace(key, "-", "_"))}_DB_USER" = db.username
    }
  ]...)

  db_secrets = merge([
    for key, db in module.databases.instances : {
      "${upper(replace(key, "-", "_"))}_DB_PASSWORD" = "${db.secret_arn}:password::"
    }
  ]...)

  # one() collapses the counted bastion module to a single value or null, and
  # try() keeps that safe to reference from anywhere regardless of
  # var.enable_bastion: a bare module.bastion[0] can still be evaluated inside
  # the untaken branch of a conditional.
  bastion_instance_id          = try(one(module.bastion).instance_id, null)
  bastion_session_document     = try(one(module.bastion).session_document_name, null)
  bastion_forward_documents    = try(one(module.bastion).port_forward_document_names, {})
  bastion_session_log_group    = try(one(module.bastion).session_log_group_name, null)
  bastion_operator_policy      = try(one(module.bastion).operator_policy_arn, null)
  bastion_operator_policy_name = try(one(module.bastion).operator_policy_name, null)
  bastion_patch_association    = try(one(module.bastion).patch_association_id, null)

  # try() around a counted module's output yields {} when the module is off,
  # which keeps these merges valid whichever services an account enables.
  cache_environment = try({
    REDIS_ENDPOINT = one(module.cache).endpoint
    REDIS_PORT     = tostring(one(module.cache).port)
    REDIS_USER     = one(module.cache).iam_user_name
    REDIS_TLS      = "true"
  }, {})

  # A driver only needs the writer endpoint; it discovers the replica set from
  # there. tls=true is not optional: the parameter group enforces it.
  documentdb_environment = var.enable_documentdb ? {
    MONGO_HOST = module.documentdb[0].endpoint
    MONGO_PORT = tostring(module.documentdb[0].port)
    MONGO_USER = module.documentdb[0].master_username
    MONGO_TLS  = "true"

    # The reader endpoint is separate so that read-only work can be pointed at
    # the replicas without the application having to build the address itself.
    MONGO_READER_HOST = module.documentdb[0].reader_endpoint
  } : {}

  documentdb_secrets = var.enable_documentdb ? {
    MONGO_PASSWORD = "${module.documentdb[0].secret_arn}:password::"
  } : {}

  # Aurora environment variables: cluster endpoint (writer), reader endpoint,
  # port, database name, username. The password stays in Secrets Manager.
  aurora_environment = var.enable_aurora ? {
    AURORA_HOST        = module.aurora[0].cluster_endpoint
    AURORA_READER_HOST = module.aurora[0].reader_endpoint
    AURORA_PORT        = tostring(module.aurora[0].port)
    AURORA_DB_NAME     = module.aurora[0].database_name
    AURORA_USER        = module.aurora[0].master_username
  } : {}

  aurora_secrets = var.enable_aurora ? {
    AURORA_PASSWORD = "${module.aurora[0].secret_arn}:password::"
  } : {}

  # Secret ARNs the task execution role and the bastion may read. Built with a
  # splat rather than a try() so the list length stays known at plan time.
  all_secret_arns = concat(
    module.databases.secret_arns,
    module.documentdb[*].secret_arn,
    module.aurora[*].secret_arn,
  )

  kafka_environment = try({
    KAFKA_BOOTSTRAP_SERVERS = one(module.kafka).bootstrap_brokers
    KAFKA_SECURITY_PROTOCOL = "SASL_SSL"
    KAFKA_SASL_MECHANISM    = "AWS_MSK_IAM"
  }, {})

  # Policies the task role needs to reach the cache and the broker fleet. Each
  # data store writes the policy describing its own resources; the service just
  # attaches whatever it is handed.
  #
  # A map with static keys, not a compacted list. The ARNs are created by this
  # same apply, so they are unknown while planning, and compact() on a list
  # containing unknowns makes even its length unknown — which is not enough to
  # size a for_each. Splatting a counted module gives a zero- or one-element
  # list whose length *is* known, so the key set is decided by whether the
  # module is enabled and only the ARN waits for apply.
  task_policy_arns = merge(
    { for arn in module.cache[*].client_policy_arn : "cache" => arn },
    { for arn in module.kafka[*].client_policy_arn : "kafka" => arn },
  )
}

# ---------------------------------------------------------------------------
# Network
# ---------------------------------------------------------------------------

module "network" {
  source = "../../modules/network"

  name        = local.name_prefix
  region      = var.region
  vpc_cidr    = var.vpc_cidr
  az_count    = var.az_count
  kms_key_arn = local.kms_key_arn

  single_nat_gateway         = var.single_nat_gateway
  enable_interface_endpoints = var.enable_interface_endpoints
  flow_logs_retention_days   = var.log_retention_days

  flow_logs_traffic_type             = var.flow_logs_traffic_type
  flow_logs_max_aggregation_interval = var.flow_logs_max_aggregation_interval

  # Which endpoints, and the account perimeter on the Secrets Manager one.
  # See endpoints.tf.
  interface_endpoint_services = var.interface_endpoint_services
  interface_endpoint_policies = local.interface_endpoint_policies

  tags = local.common_tags
}

# ---------------------------------------------------------------------------
# Ingress
# ---------------------------------------------------------------------------

module "alb" {
  source = "../../modules/alb"

  name       = local.name_prefix
  vpc_id     = module.network.vpc_id
  vpc_cidr   = module.network.vpc_cidr
  subnet_ids = module.network.public_subnet_ids

  # Resolved from alb_ingress_preset; see ingress-presets.tf.
  ingress_cidrs = local.alb_ingress_cidrs
  target_port   = var.container_port

  # Ports app stacks may attach a target group on. See variables.tf.
  additional_target_ports = var.alb_target_ports
  health_check_path       = var.health_check_path
  # Null until a certificate exists and is validated; see certificate.tf.
  certificate_arn            = local.certificate_arn
  enable_https               = local.https_enabled
  enable_deletion_protection = var.alb_deletion_protection

  # The one log this stack was missing: who asked for what, and what the load
  # balancer answered. CloudWatch metrics give you the rate of 5xx, not which
  # request produced them.
  access_logs_bucket = var.enable_alb_access_logs ? aws_s3_bucket.alb_logs[0].id : null

  tags = local.common_tags

  # The load balancer refuses to come up if it cannot already write to the
  # bucket, so the policy has to land first.
  depends_on = [aws_s3_bucket_policy.alb_logs]
}

# ---------------------------------------------------------------------------
# Additional load balancers
#
# Each additional_albs key gets its own ALB, security group, listeners, target
# group and CloudWatch metrics. Apps select which ALB to attach to by setting
# alb_name in their tfvars.
# ---------------------------------------------------------------------------

module "additional_albs" {
  source   = "../../modules/alb"
  for_each = var.additional_albs

  name       = "${local.name_prefix}-${each.key}"
  vpc_id     = module.network.vpc_id
  vpc_cidr   = module.network.vpc_cidr
  subnet_ids = module.network.public_subnet_ids

  ingress_cidrs          = local.alb_ingress_cidrs
  target_port            = each.value.target_port
  additional_target_ports = each.value.additional_target_ports
  health_check_path      = each.value.health_check_path

  certificate_arn            = local.certificate_arn
  enable_https               = local.https_enabled
  enable_deletion_protection = var.alb_deletion_protection

  access_logs_bucket = var.enable_alb_access_logs ? aws_s3_bucket.alb_logs[0].id : null

  tags = local.common_tags

  depends_on = [aws_s3_bucket_policy.alb_logs]
}

# ---------------------------------------------------------------------------
# Data tier
#
# Built before the compute tier: the tasks need the endpoints and credential
# secrets these produce. Reachability rules live in data-access.tf.
# ---------------------------------------------------------------------------

module "databases" {
  source = "../../modules/rds-postgres"

  name       = local.name_prefix
  vpc_id     = module.network.vpc_id
  subnet_ids = module.network.data_subnet_ids

  databases      = var.databases
  engine_version = var.postgres_version
  kms_key_arn    = local.kms_key_arn

  backup_retention_period      = var.db_backup_retention_period
  deletion_protection          = var.db_deletion_protection
  skip_final_snapshot          = var.db_skip_final_snapshot
  performance_insights_enabled = var.db_performance_insights
  apply_immediately            = var.db_apply_immediately

  tags = local.common_tags
}

# Aurora PostgreSQL cluster. Off by default: enable it once the workload
# needs Aurora's shared storage, automatic failover and I/O-optimised tier.
module "aurora" {
  source = "../../modules/aurora-postgres"
  count  = var.enable_aurora ? 1 : 0

  name       = local.name_prefix
  vpc_id     = module.network.vpc_id
  subnet_ids = module.network.data_subnet_ids

  database_name   = var.aurora_database_name
  master_username = var.aurora_master_username
  engine_version  = var.aurora_engine_version
  storage_type    = var.aurora_storage_type
  instances       = var.aurora_instances
  kms_key_arn     = local.kms_key_arn

  backup_retention_period = var.aurora_backup_retention_period
  deletion_protection     = var.aurora_deletion_protection
  skip_final_snapshot     = var.aurora_skip_final_snapshot
  apply_immediately       = var.aurora_apply_immediately

  extra_cluster_parameters  = var.aurora_extra_cluster_parameters
  extra_instance_parameters = var.aurora_extra_instance_parameters

  tags = local.common_tags
}

module "cache" {
  source = "../../modules/elasticache-valkey"
  count  = var.enable_cache ? 1 : 0

  name       = local.name_prefix
  vpc_id     = module.network.vpc_id
  subnet_ids = module.network.data_subnet_ids

  node_type               = var.cache_node_type
  num_node_groups         = var.cache_shards
  replicas_per_node_group = var.cache_replicas_per_shard
  multi_az_enabled        = var.cache_multi_az

  kms_key_arn              = local.kms_key_arn
  snapshot_retention_limit = var.cache_snapshot_retention
  log_retention_days       = var.log_retention_days

  tags = local.common_tags

}

# MongoDB-compatible document store. Off by default: it is a cluster, not a
# single instance, so it is the second most expensive thing this stack can
# create. See the README for when DynamoDB is the better answer.
module "documentdb" {
  source = "../../modules/documentdb"
  count  = var.enable_documentdb ? 1 : 0

  name       = local.name_prefix
  vpc_id     = module.network.vpc_id
  subnet_ids = module.network.data_subnet_ids

  engine_version = var.documentdb_version
  instance_class = var.documentdb_instance_class
  instance_count = var.documentdb_instance_count

  serverless_min_capacity = var.documentdb_serverless_min_capacity
  serverless_max_capacity = var.documentdb_serverless_max_capacity

  kms_key_arn                  = local.kms_key_arn
  backup_retention_period      = var.documentdb_backup_retention_period
  deletion_protection          = var.documentdb_deletion_protection
  skip_final_snapshot          = var.documentdb_skip_final_snapshot
  performance_insights_enabled = var.documentdb_performance_insights

  tags = local.common_tags

}

module "kafka" {
  source = "../../modules/msk"
  count  = var.enable_kafka ? 1 : 0

  name   = local.name_prefix
  vpc_id = module.network.vpc_id

  # MSK accepts at most three client subnets, one per AZ.
  subnet_ids = slice(module.network.data_subnet_ids, 0, min(var.az_count, 3))

  broker_instance_type = var.kafka_broker_instance_type
  brokers_per_az       = var.kafka_brokers_per_az
  broker_volume_size   = var.kafka_broker_volume_size
  kafka_version        = var.kafka_version

  kms_key_arn                   = local.kms_key_arn
  cloudwatch_log_retention_days = var.log_retention_days

  tags = local.common_tags

}

# ---------------------------------------------------------------------------
# Compute
# ---------------------------------------------------------------------------

# ENI trunking raises how many awsvpc tasks fit on a container instance from a
# handful to dozens. It only matters in EC2 mode, and it is an account-wide
# setting rather than a cluster one: with two environments in the same account,
# exactly one of them may manage it, which is what manage_ecs_account_settings
# is for.
resource "aws_ecs_account_setting_default" "awsvpc_trunking" {
  count = var.compute_mode == "ec2" && var.manage_ecs_account_settings ? 1 : 0

  name  = "awsvpcTrunking"
  value = "enabled"
}

module "service" {
  source = "../../modules/ecs-service"

  name       = local.name_prefix
  region     = var.region
  vpc_id     = module.network.vpc_id
  subnet_ids = module.network.app_subnet_ids

  target_group_arn      = module.alb.target_group_arn
  alb_security_group_id = module.alb.security_group_id

  desired_count   = var.task_count
  min_count       = var.task_min_count
  max_count       = var.task_max_count
  container_image = var.container_image
  container_port  = var.container_port
  task_cpu        = var.task_cpu
  task_memory     = var.task_memory

  compute_mode     = var.compute_mode
  cpu_architecture = var.cpu_architecture

  # Fargate placement, used only when compute_mode is "fargate".
  fargate_on_demand_base   = var.fargate_on_demand_base
  fargate_on_demand_weight = var.fargate_on_demand_weight
  fargate_spot_weight      = var.fargate_spot_weight

  container_insights = var.container_insights
  action_logs        = local.ecs_action_logs

  # EC2 capacity, used only when compute_mode is "ec2".
  ec2_instance_types                  = var.ec2_instance_types
  ec2_ami_ssm_parameter               = var.ec2_ami_ssm_parameter
  ec2_min_size                        = var.ec2_min_size
  ec2_max_size                        = var.ec2_max_size
  ec2_on_demand_base_capacity         = var.ec2_on_demand_base_capacity
  ec2_on_demand_percentage_above_base = var.ec2_on_demand_percentage_above_base
  ec2_target_capacity                 = var.ec2_target_capacity

  container_environment = merge(
    local.db_environment,
    local.documentdb_environment,
    local.aurora_environment,
    local.cache_environment,
    local.kafka_environment,
    {
      ENVIRONMENT = var.environment
      AWS_REGION  = var.region
    },
  )
  container_secrets           = merge(local.db_secrets, local.documentdb_secrets, local.aurora_secrets)
  readable_secret_arns        = local.all_secret_arns
  additional_task_policy_arns = local.task_policy_arns

  kms_key_arn        = local.kms_key_arn
  log_retention_days = var.log_retention_days

  tags = local.common_tags

  # A target group can only accept registrations once it is attached to a
  # listener, so the service must not race ahead of the load balancer.
  # The key policy must also be in place before ECS creates encrypted log
  # groups and secrets.
  depends_on = [module.alb]
}

# ---------------------------------------------------------------------------
# Management access
# ---------------------------------------------------------------------------

module "bastion" {
  source = "../../modules/bastion"
  count  = var.enable_bastion ? 1 : 0

  name      = local.name_prefix
  vpc_id    = module.network.vpc_id
  vpc_cidr  = module.network.vpc_cidr
  subnet_id = module.network.app_subnet_ids[0]

  instance_type      = var.bastion_instance_type
  kms_key_arn        = local.kms_key_arn
  log_retention_days = var.log_retention_days

  # Egress only towards what actually exists in this account. Each entry
  # becomes one security group rule keyed on the port, so two entries with
  # the same port (e.g. postgres 5432 and aurora 5432) would create a
  # duplicate rule AWS rejects. Aurora shares the postgres port, so a
  # single "postgres" entry covers both.
  data_tier_ports = merge(
    length(var.databases) > 0 || var.enable_aurora ? { postgres = 5432 } : {},
    var.enable_documentdb ? { mongodb = module.documentdb[0].port } : {},
    try({ valkey = one(module.cache).port }, {}),
    try({ kafka = one(module.kafka).client_port }, {}),
  )

  # Lets the infra team pull the master credentials on the box instead of
  # copying them around by hand.
  readable_secret_arns = local.all_secret_arns

  region = var.region

  # One port forwarding document per database, each with the endpoint baked in,
  # so a tunnel through the bastion cannot be repointed at another address by
  # whoever opens it. Local ports start at 15432 and count up, so several
  # tunnels can be open side by side without colliding with a Postgres the
  # developer already runs on 5432.
  port_forward_targets = merge(
    {
      for i, key in sort(keys(module.databases.instances)) : key => {
        host       = module.databases.instances[key].address
        port       = module.databases.instances[key].port
        local_port = 15432 + i
      }
    },
    var.enable_aurora ? {
      aurora = {
        host       = module.aurora[0].cluster_endpoint
        port       = module.aurora[0].port
        local_port = 25432
      }
    } : {},
    var.enable_documentdb ? {
      mongodb = {
        host       = module.documentdb[0].endpoint
        port       = module.documentdb[0].port
        local_port = 37017
      }
    } : {},
    # The cache, so a developer can reach it the same way as a database rather
    # than falling back to AWS-StartPortForwardingSessionToRemoteHost — which
    # would tunnel to any address the bastion can reach, and is exactly what the
    # per-target documents exist to avoid.
    var.enable_aurora ? {
      aurora-reader = {
        host       = module.aurora[0].reader_endpoint
        port       = module.aurora[0].port
        local_port = 25433
      }
    } : {},
    var.enable_cache ? {
      valkey = {
        host       = one(module.cache).endpoint
        port       = one(module.cache).port
        local_port = 16379
      }
    } : {},
  )

  session_idle_timeout_minutes    = var.session_idle_timeout_minutes
  session_max_duration_minutes    = var.session_max_duration_minutes
  manage_account_session_defaults = var.manage_account_session_defaults
  create_operator_policy          = var.create_bastion_operator_policy

  enable_patching = var.enable_bastion_patching
  patch_schedule  = var.bastion_patch_schedule

  tags = local.common_tags

}

# ---------------------------------------------------------------------------
# Monitoring and cost guardrails
#
# Built last, because it watches everything above. The module is handed only
# what exists: an account without Kafka carries no Kafka alarms rather than a
# set that sits in INSUFFICIENT_DATA forever.
# ---------------------------------------------------------------------------

module "observability" {
  source = "../../modules/observability"

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  name       = local.name_prefix
  region     = var.region
  account_id = local.account_id

  kms_key_arn  = local.kms_key_arn
  alert_emails = var.alert_emails

  # --- Cost -----------------------------------------------------------------
  enable_cost_guardrails          = var.enable_cost_guardrails
  monthly_budget_usd              = var.monthly_budget_usd
  budget_forecast_threshold       = var.budget_forecast_threshold
  budget_tag_filter               = var.budget_tag_filter
  enable_cost_anomaly_detection   = var.enable_cost_anomaly_detection
  anomaly_impact_threshold_usd    = var.anomaly_impact_threshold_usd
  enable_billing_alarm            = var.enable_billing_alarm
  enable_budget_action            = var.enable_budget_action
  budget_action_roles             = var.budget_action_roles
  budget_action_threshold_percent = var.budget_action_threshold_percent
  budget_action_approval_model    = var.budget_action_approval_model

  # --- What to watch --------------------------------------------------------
  alb = {
    arn_suffix              = module.alb.arn_suffix
    target_group_arn_suffix = module.alb.target_group_arn_suffix
  }

  ecs = {
    cluster_name           = module.service.cluster_name
    service_name           = module.service.service_name
    log_group_name         = module.service.log_group_name
    min_tasks              = coalesce(var.task_min_count, var.task_count)
    max_tasks              = var.task_max_count
    container_insights     = var.container_insights
    autoscaling_group_name = module.service.autoscaling_group_name
    asg_max_size           = var.compute_mode == "ec2" ? var.ec2_max_size : null
  }

  # Keys come from var.databases (known at plan time) rather than from
  # module.databases.instances (known after apply). The values that need the
  # module output (identifier) are inside the map, not in the keys, so
  # for_each in the observability module can size itself without waiting.
  databases = {
    for key, cfg in var.databases : key => {
      identifier        = "${local.name_prefix}-${key}"
      instance_class    = cfg.instance_class
      allocated_storage = cfg.allocated_storage
    }
  }

  # Deliberately not try(): a try() wrapping anything unknown at plan time
  # makes the *whole* result unknown, including the attributes derived from
  # plain variables. That is fine for a value fed to an argument, and fatal for
  # one that has to size a count or a for_each. Gating on the enable_* variable
  # instead keeps the object's shape, and the plan-time facts inside it, known.
  cache = var.enable_cache ? {
    replication_group_id = module.cache[0].replication_group_id
    member_clusters      = module.cache[0].member_clusters
    node_count           = module.cache[0].node_count
    has_replicas         = module.cache[0].has_replicas
  } : null

  documentdb = var.enable_documentdb ? {
    cluster_identifier   = module.documentdb[0].cluster_identifier
    instance_identifiers = module.documentdb[0].instance_identifiers
    instance_count       = module.documentdb[0].instance_count
    instance_class       = module.documentdb[0].instance_class
    has_replicas         = var.documentdb_instance_count > 1
  } : null

  kafka = var.enable_kafka ? {
    cluster_name       = module.kafka[0].cluster_name
    broker_count       = module.kafka[0].broker_count
    broker_volume_size = module.kafka[0].broker_volume_size
  } : null

  bastion = var.enable_bastion ? {
    instance_id       = module.bastion[0].instance_id
    session_log_group = module.bastion[0].session_log_group_name
  } : null

  nat_gateway_ids     = module.network.nat_gateway_ids
  flow_log_group_name = module.network.flow_log_group_name

  # --- Tuning ---------------------------------------------------------------
  thresholds                = var.alarm_thresholds
  alarm_evaluation_periods  = var.alarm_evaluation_periods
  enable_log_metric_filters = var.enable_log_metric_filters
  enable_flow_log_alarm     = var.enable_flow_log_alarm
  enable_dashboard          = var.enable_dashboard

  tags = local.common_tags

}

# ---------------------------------------------------------------------------
# Honeypot
#
# Three layers of deception: a WAF tarpit on the ALBs that returns fake pages
# for known scanner paths, a silent canary instance inside the VPC that alarms
# on any connection, and a canary credential in Secrets Manager that fires
# when anyone reads it. Combined cost ~10 USD/month.
# ---------------------------------------------------------------------------

module "honeypot" {
  source = "../../modules/honeypot"
  count  = var.enable_honeypot ? 1 : 0

  name      = local.name_prefix
  vpc_id    = module.network.vpc_id
  vpc_cidr  = module.network.vpc_cidr
  subnet_id = module.network.data_subnet_ids[0]

  alb_arns = concat(
    [module.alb.arn],
    [for alb in module.additional_albs : alb.arn],
  )

  kms_key_arn        = local.kms_key_arn
  sns_topic_arn      = module.observability.topic_arn
  log_retention_days = var.log_retention_days

  tags = local.common_tags
}
