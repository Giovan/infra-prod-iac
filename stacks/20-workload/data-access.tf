# ---------------------------------------------------------------------------
# Who may reach the data tier
#
# Every path into Postgres, the cache and the brokers is declared here, in one
# file, on purpose: reviewing data exposure should mean reading one screen
# rather than chasing security group references through six modules.
#
# All three sit in subnets whose route tables have no default route, so there is
# no path to or from the internet regardless of these rules. What follows is the
# complete set of things allowed to open a connection to any of them.
#
# These rules live in the stack rather than inside the data modules for a
# structural reason too: the ECS module already consumes their endpoints, IAM
# policies and secret ARNs, so having them consume the ECS security group in
# return would be a dependency cycle Terraform cannot resolve.
# ---------------------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "postgres_from_tasks" {
  security_group_id            = module.databases.security_group_id
  description                  = "Postgres from the ECS tasks"
  referenced_security_group_id = module.service.security_group_id
  from_port                    = module.databases.port
  to_port                      = module.databases.port
  ip_protocol                  = "tcp"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-db-from-tasks" })
}

resource "aws_vpc_security_group_ingress_rule" "postgres_from_bastion" {
  count = var.enable_bastion ? 1 : 0

  security_group_id            = module.databases.security_group_id
  description                  = "Postgres from the infra-team bastion"
  referenced_security_group_id = module.bastion[0].security_group_id
  from_port                    = module.databases.port
  to_port                      = module.databases.port
  ip_protocol                  = "tcp"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-db-from-bastion" })
}

# --- Aurora PostgreSQL -----------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "aurora_from_tasks" {
  count = var.enable_aurora ? 1 : 0

  security_group_id            = module.aurora[0].security_group_id
  description                  = "Aurora Postgres from the ECS tasks"
  referenced_security_group_id = module.service.security_group_id
  from_port                    = module.aurora[0].port
  to_port                      = module.aurora[0].port
  ip_protocol                  = "tcp"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-aurora-from-tasks" })
}

resource "aws_vpc_security_group_ingress_rule" "aurora_from_bastion" {
  count = var.enable_aurora && var.enable_bastion ? 1 : 0

  security_group_id            = module.aurora[0].security_group_id
  description                  = "Aurora Postgres from the infra-team bastion"
  referenced_security_group_id = module.bastion[0].security_group_id
  from_port                    = module.aurora[0].port
  to_port                      = module.aurora[0].port
  ip_protocol                  = "tcp"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-aurora-from-bastion" })
}

# --- DocumentDB ------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "documentdb_from_tasks" {
  count = var.enable_documentdb ? 1 : 0

  security_group_id            = module.documentdb[0].security_group_id
  description                  = "MongoDB from the ECS tasks"
  referenced_security_group_id = module.service.security_group_id
  from_port                    = module.documentdb[0].port
  to_port                      = module.documentdb[0].port
  ip_protocol                  = "tcp"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-docdb-from-tasks" })
}

resource "aws_vpc_security_group_ingress_rule" "documentdb_from_bastion" {
  count = var.enable_documentdb && var.enable_bastion ? 1 : 0

  security_group_id            = module.documentdb[0].security_group_id
  description                  = "MongoDB from the infra-team bastion"
  referenced_security_group_id = module.bastion[0].security_group_id
  from_port                    = module.documentdb[0].port
  to_port                      = module.documentdb[0].port
  ip_protocol                  = "tcp"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-docdb-from-bastion" })
}

# --- Cache -----------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "cache_from_tasks" {
  count = var.enable_cache ? 1 : 0

  security_group_id            = module.cache[0].security_group_id
  description                  = "Valkey from the ECS tasks"
  referenced_security_group_id = module.service.security_group_id
  from_port                    = module.cache[0].port
  to_port                      = module.cache[0].port
  ip_protocol                  = "tcp"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-cache-from-tasks" })
}

resource "aws_vpc_security_group_ingress_rule" "cache_from_bastion" {
  count = var.enable_cache && var.enable_bastion ? 1 : 0

  security_group_id            = module.cache[0].security_group_id
  description                  = "Valkey from the infra-team bastion"
  referenced_security_group_id = module.bastion[0].security_group_id
  from_port                    = module.cache[0].port
  to_port                      = module.cache[0].port
  ip_protocol                  = "tcp"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-cache-from-bastion" })
}

# --- Kafka -----------------------------------------------------------------
#
# Port 9098 only: the SASL/IAM-over-TLS listener. The plaintext 9092 and
# certificate-based 9094 listeners are disabled on the cluster itself.

resource "aws_vpc_security_group_ingress_rule" "kafka_from_tasks" {
  count = var.enable_kafka ? 1 : 0

  security_group_id            = module.kafka[0].security_group_id
  description                  = "Kafka SASL/IAM from the ECS tasks"
  referenced_security_group_id = module.service.security_group_id
  from_port                    = module.kafka[0].client_port
  to_port                      = module.kafka[0].client_port
  ip_protocol                  = "tcp"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-kafka-from-tasks" })
}

resource "aws_vpc_security_group_ingress_rule" "kafka_from_bastion" {
  count = var.enable_kafka && var.enable_bastion ? 1 : 0

  security_group_id            = module.kafka[0].security_group_id
  description                  = "Kafka SASL/IAM from the infra-team bastion"
  referenced_security_group_id = module.bastion[0].security_group_id
  from_port                    = module.kafka[0].client_port
  to_port                      = module.kafka[0].client_port
  ip_protocol                  = "tcp"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-kafka-from-bastion" })
}
