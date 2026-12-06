locals {
  tags = merge(var.tags, { module = "aurora-postgres" })

  major_version = split(".", var.engine_version)[0]
  family        = "aurora-postgresql${local.major_version}"

  # Hardened cluster defaults. rds.force_ssl rejects unencrypted connections.
  default_cluster_parameters = {
    "rds.force_ssl" = { value = "1", apply_method = "pending-reboot" }
  }

  # Hardened instance defaults, same as the standalone rds-postgres module.
  default_instance_parameters = {
    "log_connections"            = { value = "1", apply_method = "immediate" }
    "log_disconnections"         = { value = "1", apply_method = "immediate" }
    "log_min_duration_statement" = { value = "1000", apply_method = "immediate" }
  }

  cluster_parameters  = merge(local.default_cluster_parameters, var.extra_cluster_parameters)
  instance_parameters = merge(local.default_instance_parameters, var.extra_instance_parameters)

  # Per-instance resolution: null means "inherit the module-level value".
  monitoring = {
    for k, inst in var.instances :
    k => inst.monitoring_interval != null ? inst.monitoring_interval : var.monitoring_interval
  }

  insights = {
    for k, inst in var.instances :
    k => inst.performance_insights_enabled != null ? inst.performance_insights_enabled : var.performance_insights_enabled
  }

  wants_monitoring = anytrue([for v in values(local.monitoring) : v > 0])
}

# ---------------------------------------------------------------------------
# Subnet group and security group
# ---------------------------------------------------------------------------

resource "aws_db_subnet_group" "this" {
  name_prefix = "${var.name}-aurora-"
  description = "Isolated data-tier subnets for ${var.name} Aurora cluster"
  subnet_ids  = var.subnet_ids

  tags = merge(local.tags, { Name = "${var.name}-aurora-db" })

  lifecycle {
    create_before_destroy = true
  }
}

# One security group shared by the cluster and every instance. It ships with
# no rules: the workload stack owns the ingress rules so that all database
# reachability is declared in a single, reviewable place.
resource "aws_security_group" "this" {
  name_prefix = "${var.name}-aurora-db-"
  description = "Aurora Postgres cluster for ${var.name}. Ingress is granted by the workload stack."
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-aurora-db" })

  lifecycle {
    create_before_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Parameter groups
# ---------------------------------------------------------------------------

resource "aws_rds_cluster_parameter_group" "this" {
  name_prefix = "${var.name}-aurora-cluster-"
  family      = local.family
  description = "Hardened Aurora cluster defaults for ${var.name}"

  dynamic "parameter" {
    for_each = local.cluster_parameters

    content {
      name         = parameter.key
      value        = parameter.value.value
      apply_method = parameter.value.apply_method
    }
  }

  tags = local.tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_db_parameter_group" "this" {
  name_prefix = "${var.name}-aurora-instance-"
  family      = local.family
  description = "Hardened Aurora instance defaults for ${var.name}"

  dynamic "parameter" {
    for_each = local.instance_parameters

    content {
      name         = parameter.key
      value        = parameter.value.value
      apply_method = parameter.value.apply_method
    }
  }

  tags = local.tags

  lifecycle {
    create_before_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Enhanced monitoring role
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "monitoring_assume" {
  count = local.wants_monitoring ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["monitoring.rds.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "monitoring" {
  count = local.wants_monitoring ? 1 : 0

  name_prefix        = "${substr(var.name, 0, 20)}-auroramon-"
  assume_role_policy = data.aws_iam_policy_document.monitoring_assume[0].json

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "monitoring" {
  count = local.wants_monitoring ? 1 : 0

  role       = aws_iam_role.monitoring[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# ---------------------------------------------------------------------------
# Cluster
# ---------------------------------------------------------------------------

resource "aws_rds_cluster" "this" {
  cluster_identifier = "${var.name}-aurora"

  engine         = "aurora-postgresql"
  engine_version = var.engine_version
  port           = var.port

  database_name   = var.database_name
  master_username = var.master_username

  # AWS generates the master password, stores it in Secrets Manager and owns
  # its rotation. The plaintext password never enters the Terraform state.
  manage_master_user_password   = true
  master_user_secret_kms_key_id = var.kms_key_arn

  db_subnet_group_name            = aws_db_subnet_group.this.name
  vpc_security_group_ids          = [aws_security_group.this.id]
  db_cluster_parameter_group_name = aws_rds_cluster_parameter_group.this.name
  network_type                    = "IPV4"

  storage_type      = var.storage_type
  storage_encrypted = true
  kms_key_id        = var.kms_key_arn

  backup_retention_period      = var.backup_retention_period
  preferred_backup_window      = var.backup_window
  preferred_maintenance_window = var.maintenance_window
  copy_tags_to_snapshot        = true

  enabled_cloudwatch_logs_exports     = ["postgresql"]
  iam_database_authentication_enabled = false

  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : "${var.name}-aurora-final"

  apply_immediately = var.apply_immediately

  tags = merge(local.tags, { Name = "${var.name}-aurora" })

  lifecycle {
    ignore_changes = [engine_version]
  }
}

# ---------------------------------------------------------------------------
# Instances
#
# Aurora chooses the writer from the first instance created, then uses
# promotion_tier for failover: tier 0 is promoted first. Give the largest
# instance tier 0 so a failover does not shrink the writer.
# ---------------------------------------------------------------------------

resource "aws_rds_cluster_instance" "this" {
  for_each = var.instances

  identifier         = "${var.name}-${each.key}"
  cluster_identifier = aws_rds_cluster.this.id
  engine             = aws_rds_cluster.this.engine
  engine_version     = aws_rds_cluster.this.engine_version
  instance_class     = each.value.instance_class

  db_parameter_group_name = aws_db_parameter_group.this.name

  availability_zone = each.value.availability_zone
  promotion_tier    = each.value.promotion_tier

  auto_minor_version_upgrade = true
  publicly_accessible        = false
  ca_cert_identifier         = var.ca_cert_identifier

  monitoring_interval = local.monitoring[each.key]
  monitoring_role_arn = local.monitoring[each.key] > 0 ? aws_iam_role.monitoring[0].arn : null

  performance_insights_enabled          = local.insights[each.key]
  performance_insights_kms_key_id       = local.insights[each.key] ? coalesce(each.value.performance_insights_kms_key_id, var.kms_key_arn) : null
  performance_insights_retention_period = local.insights[each.key] ? var.performance_insights_retention_period : null

  tags = merge(local.tags, { Name = "${var.name}-${each.key}" })

  lifecycle {
    ignore_changes = [engine_version]
  }
}
