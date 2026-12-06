data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  tags = merge(var.tags, { module = "elasticache-valkey" })

  # Replication group ids are limited to 40 characters, lowercase.
  group_id = substr(lower("${var.name}-valkey"), 0, 40)

  # Parameter groups take no name_prefix, so the family is folded into the name:
  # an engine major upgrade needs a new group, and this makes the replacement
  # land on a distinct name instead of colliding with the old one.
  parameter_group_name = substr(lower("${var.name}-${var.parameter_group_family}"), 0, 255)

  # User ids are capped at 40 characters and may not end in a hyphen, and for
  # IAM auth the id and the name have to be the same string.
  iam_user_name = trimsuffix(substr(lower("${var.name}-${var.iam_user_name}"), 0, 40), "-")
}

resource "aws_elasticache_subnet_group" "this" {
  name        = local.group_id
  description = "Isolated data-tier subnets for ${var.name}"
  subnet_ids  = var.subnet_ids

  tags = local.tags
}

# No rules here on purpose: the workload stack declares every path into the
# data tier in one file.
resource "aws_security_group" "this" {
  name_prefix = "${var.name}-cache-"
  description = "Valkey cache for ${var.name}. Ingress is granted by the workload stack."
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-cache" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_elasticache_parameter_group" "this" {
  name        = local.parameter_group_name
  family      = var.parameter_group_family
  description = "Valkey parameters for ${var.name}"

  dynamic "parameter" {
    for_each = var.parameters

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
# IAM authentication
#
# The application signs a short-lived token with its task role instead of
# holding a password. ElastiCache still needs a user and a user group to map
# that IAM principal onto an ACL.
# ---------------------------------------------------------------------------

# There is deliberately no "default" user here. That is a Redis-era
# requirement: a Redis user group had to contain one, so the pattern was to add
# a disabled default to neuter the unauthenticated identity. Valkey both
# forbids it and makes it unnecessary —
#
#   "Valkey users must use either password protection or IAM authentication."
#   "There is no default user requirement. When the Valkey user group is
#    attached to clusters, the default user requirement is automatically
#    disabled."
#
# So a Valkey group rejects a no-password-required user outright, and attaching
# the group turns the default user off by itself. The result is stricter than
# the disabled-default trick, with one fewer user to reason about.
resource "aws_elasticache_user" "app" {
  count = var.enable_iam_auth ? 1 : 0

  # Identical on purpose: "for IAM-enabled ElastiCache users the username and
  # user id properties must be identical". The name is therefore also what the
  # signed token is issued against, so the client has to ask for this exact
  # string — module.cache.iam_user_name reports it, and the stack passes it to
  # the tasks as REDIS_USER.
  #
  # It carries the environment prefix because user ids are unique per account
  # and region: two environments in one account would otherwise both want
  # "appuser". Capped at 40 characters, which is the user id limit, and any
  # hyphen left dangling by that cut is trimmed since an id may not end in one.
  user_id   = local.iam_user_name
  user_name = local.iam_user_name

  engine        = "valkey"
  access_string = var.access_string

  authentication_mode {
    type = "iam"
  }

  tags = local.tags
}

resource "aws_elasticache_user_group" "this" {
  count = var.enable_iam_auth ? 1 : 0

  user_group_id = local.group_id
  engine        = "valkey"

  user_ids = [aws_elasticache_user.app[0].user_id]

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Cache
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "slow" {
  name              = "/aws/elasticache/${var.name}/slow-log"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = local.tags
}

resource "aws_cloudwatch_log_group" "engine" {
  name              = "/aws/elasticache/${var.name}/engine-log"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = local.tags
}

resource "aws_elasticache_replication_group" "this" {
  replication_group_id = local.group_id
  description          = "Valkey cache for ${var.name}"

  engine         = "valkey"
  engine_version = var.engine_version
  node_type      = var.node_type
  port           = var.port

  parameter_group_name = aws_elasticache_parameter_group.this.name
  subnet_group_name    = aws_elasticache_subnet_group.this.name
  security_group_ids   = [aws_security_group.this.id]

  num_node_groups         = var.num_node_groups
  replicas_per_node_group = var.replicas_per_node_group

  # Failover needs somewhere to fail over to.
  automatic_failover_enabled = var.replicas_per_node_group > 0
  multi_az_enabled           = var.multi_az_enabled && var.replicas_per_node_group > 0

  at_rest_encryption_enabled = true
  kms_key_id                 = var.kms_key_arn
  transit_encryption_enabled = true
  transit_encryption_mode    = "required"
  user_group_ids             = var.enable_iam_auth ? [aws_elasticache_user_group.this[0].id] : null

  auto_minor_version_upgrade = var.auto_minor_version_upgrade
  maintenance_window         = var.maintenance_window
  snapshot_retention_limit   = var.snapshot_retention_limit
  snapshot_window            = var.snapshot_retention_limit > 0 ? var.snapshot_window : null
  apply_immediately          = var.apply_immediately

  log_delivery_configuration {
    destination      = aws_cloudwatch_log_group.slow.name
    destination_type = "cloudwatch-logs"
    log_format       = "json"
    log_type         = "slow-log"
  }

  log_delivery_configuration {
    destination      = aws_cloudwatch_log_group.engine.name
    destination_type = "cloudwatch-logs"
    log_format       = "json"
    log_type         = "engine-log"
  }

  tags = merge(local.tags, { Name = local.group_id })
}

# ---------------------------------------------------------------------------
# Client policy
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "client" {
  count = var.enable_iam_auth ? 1 : 0

  statement {
    sid     = "ConnectAsAppUser"
    effect  = "Allow"
    actions = ["elasticache:Connect"]
    resources = [
      aws_elasticache_replication_group.this.arn,
      "arn:${data.aws_partition.current.partition}:elasticache:*:${data.aws_caller_identity.current.account_id}:user:${aws_elasticache_user.app[0].user_id}",
    ]
  }
}

resource "aws_iam_policy" "client" {
  count = var.enable_iam_auth ? 1 : 0

  name_prefix = "${substr(var.name, 0, 20)}-cache-"
  description = "Connect to the ${var.name} Valkey cache as ${var.iam_user_name}"
  policy      = data.aws_iam_policy_document.client[0].json

  tags = local.tags
}
