locals {
  tags = merge(var.tags, { module = "rds-postgres" })

  major_version = split(".", var.engine_version)[0]
  family        = "postgres${local.major_version}"

  # rds.force_ssl rejects any unencrypted client connection at the server.
  default_parameters = {
    "rds.force_ssl"              = { value = "1", apply_method = "pending-reboot" }
    "log_connections"            = { value = "1", apply_method = "immediate" }
    "log_disconnections"         = { value = "1", apply_method = "immediate" }
    "log_min_duration_statement" = { value = "1000", apply_method = "immediate" }
  }

  parameters = merge(local.default_parameters, var.extra_parameters)

  # Per-instance resolution for the settings that carry a null default: null
  # means "inherit the module-level value". Written out rather than coalesce()
  # because coalesce treats false and 0 as values to keep — which is correct
  # here — but reads as though it might not, and both of these have a
  # meaningful false/zero.
  monitoring = {
    for k, db in var.databases :
    k => db.monitoring_interval != null ? db.monitoring_interval : var.monitoring_interval
  }

  insights = {
    for k, db in var.databases :
    k => db.performance_insights_enabled != null ? db.performance_insights_enabled : var.performance_insights_enabled
  }

  # One shared role serves every instance, so it exists when any of them asks.
  wants_monitoring = anytrue([for v in values(local.monitoring) : v > 0])
}

resource "aws_db_subnet_group" "this" {
  name_prefix = "${var.name}-"
  description = "Isolated data-tier subnets for ${var.name}"
  subnet_ids  = var.subnet_ids

  tags = merge(local.tags, { Name = "${var.name}-db" })

  lifecycle {
    create_before_destroy = true
  }
}

# One security group shared by every instance in this module. It intentionally
# ships with no rules: the workload stack owns the ingress rules so that all
# database reachability is declared in a single, reviewable place.
resource "aws_security_group" "this" {
  name_prefix = "${var.name}-db-"
  description = "Postgres instances for ${var.name}. Ingress is granted by the workload stack."
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-db" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_db_parameter_group" "this" {
  name_prefix = "${var.name}-"
  family      = local.family
  description = "Hardened Postgres defaults for ${var.name}"

  dynamic "parameter" {
    for_each = local.parameters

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

  name_prefix        = "${substr(var.name, 0, 20)}-rdsmon-"
  assume_role_policy = data.aws_iam_policy_document.monitoring_assume[0].json

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "monitoring" {
  count = local.wants_monitoring ? 1 : 0

  role       = aws_iam_role.monitoring[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# ---------------------------------------------------------------------------
# Instances
# ---------------------------------------------------------------------------

resource "aws_db_instance" "this" {
  for_each = var.databases

  identifier     = "${var.name}-${each.key}"
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = each.value.instance_class

  db_name  = each.value.db_name
  username = each.value.master_username
  port     = var.port

  # AWS generates the master password, stores it in Secrets Manager and owns
  # its rotation. The plaintext password never enters the Terraform state.
  manage_master_user_password   = true
  master_user_secret_kms_key_id = var.kms_key_arn

  allocated_storage     = each.value.allocated_storage
  max_allocated_storage = each.value.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = var.kms_key_arn

  # The whole point of the data tier: no public endpoint, no internet route.
  publicly_accessible    = false
  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.this.id]
  parameter_group_name   = aws_db_parameter_group.this.name
  ca_cert_identifier     = var.ca_cert_identifier

  multi_az                = each.value.multi_az
  backup_retention_period = var.backup_retention_period
  backup_window           = coalesce(each.value.backup_window, var.backup_window)
  maintenance_window      = coalesce(each.value.maintenance_window, var.maintenance_window)
  copy_tags_to_snapshot   = true

  auto_minor_version_upgrade = true
  apply_immediately          = var.apply_immediately

  monitoring_interval = local.monitoring[each.key]
  monitoring_role_arn = local.monitoring[each.key] > 0 ? aws_iam_role.monitoring[0].arn : null

  performance_insights_enabled          = local.insights[each.key]
  performance_insights_kms_key_id       = local.insights[each.key] ? coalesce(each.value.performance_insights_kms_key_id, var.kms_key_arn) : null
  performance_insights_retention_period = local.insights[each.key] ? var.performance_insights_retention_period : null

  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]

  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : "${var.name}-${each.key}-final"

  tags = merge(local.tags, { Name = "${var.name}-${each.key}" })

  lifecycle {
    # A bare major version means AWS picks the minor; do not fight it on drift.
    ignore_changes = [engine_version]
  }
}
