# ---------------------------------------------------------------------------
# DocumentDB
#
# The MongoDB-compatible option: it speaks the MongoDB wire protocol, so an
# existing driver connects to it unchanged. Shaped like the Postgres module on
# purpose — isolated subnets, no public endpoint, an AWS-managed master
# credential, and a security group this module deliberately leaves empty so
# that every path into the data tier is declared in one file in the stack.
# ---------------------------------------------------------------------------

locals {
  tags = merge(var.tags, { module = "documentdb" })

  major_version = join(".", slice(split(".", var.engine_version), 0, 2))
  family        = "docdb${local.major_version}"

  serverless = var.instance_class == "db.serverless"

  # tls=enabled is the default and is restated here so that turning it off is a
  # visible edit rather than an omission. audit_logs is what makes the "audit"
  # log export actually produce anything.
  default_parameters = {
    tls                                  = "enabled"
    audit_logs                           = "enabled"
    profiler                             = "enabled"
    profiler_threshold_ms                = tostring(var.profiler_threshold_ms)
    profiler_sampling_rate               = "1.0"
    change_stream_log_retention_duration = "10800"
  }

  parameters = merge(local.default_parameters, var.extra_parameters)
}

resource "aws_docdb_subnet_group" "this" {
  name_prefix = "${var.name}-"
  description = "Isolated data-tier subnets for ${var.name}"
  subnet_ids  = var.subnet_ids

  tags = merge(local.tags, { Name = "${var.name}-docdb" })

  lifecycle {
    create_before_destroy = true
  }
}

# No rules here on purpose: the workload stack owns every ingress rule so that
# data exposure is reviewable in one place.
resource "aws_security_group" "this" {
  name_prefix = "${var.name}-docdb-"
  description = "DocumentDB for ${var.name}. Ingress is granted by the workload stack."
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-docdb" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_docdb_cluster_parameter_group" "this" {
  name_prefix = "${var.name}-"
  family      = local.family
  description = "Hardened DocumentDB defaults for ${var.name}"

  dynamic "parameter" {
    for_each = local.parameters

    content {
      name  = parameter.key
      value = parameter.value
    }
  }

  tags = local.tags

  lifecycle {
    create_before_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Cluster
# ---------------------------------------------------------------------------

resource "aws_docdb_cluster" "this" {
  cluster_identifier = "${var.name}-docdb"
  engine             = "docdb"
  engine_version     = var.engine_version
  port               = var.port

  master_username = var.master_username

  # Same arrangement as the Postgres module: AWS generates the password, stores
  # it in Secrets Manager and owns its rotation, so the plaintext never enters
  # Terraform state. Unlike RDS, DocumentDB takes no KMS key for the secret —
  # it is encrypted with the account's AWS-managed Secrets Manager key rather
  # than this stack's customer-managed one.
  manage_master_user_password = true

  db_subnet_group_name            = aws_docdb_subnet_group.this.name
  db_cluster_parameter_group_name = aws_docdb_cluster_parameter_group.this.name
  vpc_security_group_ids          = [aws_security_group.this.id]

  storage_encrypted = true
  kms_key_id        = var.kms_key_arn

  backup_retention_period      = var.backup_retention_period
  preferred_backup_window      = var.preferred_backup_window
  preferred_maintenance_window = var.preferred_maintenance_window

  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : "${var.name}-docdb-final"

  enabled_cloudwatch_logs_exports = var.enabled_cloudwatch_logs_exports
  apply_immediately               = var.apply_immediately

  # Only meaningful when the instances are db.serverless; a provisioned cluster
  # ignores it, which is why it is a dynamic block rather than always present.
  dynamic "serverless_v2_scaling_configuration" {
    for_each = local.serverless ? [1] : []

    content {
      min_capacity = var.serverless_min_capacity
      max_capacity = var.serverless_max_capacity
    }
  }

  tags = merge(local.tags, { Name = "${var.name}-docdb" })

  lifecycle {
    # A minor version bump applied by AWS should not read as drift.
    ignore_changes = [engine_version]
  }
}

resource "aws_docdb_cluster_instance" "this" {
  count = var.instance_count

  identifier         = "${var.name}-docdb-${count.index + 1}"
  cluster_identifier = aws_docdb_cluster.this.id
  instance_class     = var.instance_class

  # Lower tiers are promoted first, so instance 1 is the preferred writer and
  # the ordering of failover is deliberate rather than incidental.
  promotion_tier = count.index

  auto_minor_version_upgrade = true
  apply_immediately          = var.apply_immediately
  copy_tags_to_snapshot      = true

  # Performance Insights is not offered on serverless instances.
  enable_performance_insights = local.serverless ? false : var.performance_insights_enabled

  tags = merge(local.tags, { Name = "${var.name}-docdb-${count.index + 1}" })
}
