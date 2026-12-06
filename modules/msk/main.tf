locals {
  tags = merge(var.tags, { module = "msk" })

  broker_count = length(var.subnet_ids) * var.brokers_per_az

  # Replicate across every broker up to three copies, and require a majority of
  # those to acknowledge a write. With three brokers that survives losing one
  # without either losing data or blocking producers.
  replication_factor = min(local.broker_count, 3)
  min_insync         = local.replication_factor > 1 ? local.replication_factor - 1 : 1

  default_server_properties = {
    # Topics come from migrations or an admin path, not from a typo in a
    # producer's topic name.
    "auto.create.topics.enable"  = "false"
    "default.replication.factor" = tostring(local.replication_factor)
    "min.insync.replicas"        = tostring(local.min_insync)
    "num.partitions"             = tostring(var.num_partitions)
    "log.retention.hours"        = tostring(var.log_retention_hours)
    # Never promote a replica that is behind the failed leader: availability is
    # not worth silently dropping acknowledged writes.
    "unclean.leader.election.enable" = "false"
    "delete.topic.enable"            = "true"
  }

  server_properties = merge(local.default_server_properties, var.extra_server_properties)
}

resource "aws_msk_configuration" "this" {
  name           = "${var.name}-kafka"
  description    = "Broker defaults for ${var.name}"
  kafka_versions = [var.kafka_version]

  server_properties = join("\n", [
    for k, v in local.server_properties : "${k}=${v}"
  ])

  lifecycle {
    create_before_destroy = true
  }
}

# No rules here on purpose: the workload stack declares every path into the
# data tier in one file.
resource "aws_security_group" "this" {
  name_prefix = "${var.name}-kafka-"
  description = "MSK brokers for ${var.name}. Ingress is granted by the workload stack."
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-kafka" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_cloudwatch_log_group" "broker" {
  name              = "/aws/msk/${var.name}/broker"
  retention_in_days = var.cloudwatch_log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = local.tags
}

resource "aws_msk_cluster" "this" {
  cluster_name           = "${var.name}-kafka"
  kafka_version          = var.kafka_version
  number_of_broker_nodes = local.broker_count
  enhanced_monitoring    = var.enhanced_monitoring

  broker_node_group_info {
    instance_type   = var.broker_instance_type
    client_subnets  = var.subnet_ids
    security_groups = [aws_security_group.this.id]

    storage_info {
      ebs_storage_info {
        volume_size = var.broker_volume_size
      }
    }
  }

  # SASL/IAM only. There is no password to rotate and no anonymous path in:
  # producers and consumers authenticate as their task role.
  client_authentication {
    sasl {
      iam = true
    }

    unauthenticated = false
  }

  encryption_info {
    encryption_at_rest_kms_key_arn = var.kms_key_arn

    encryption_in_transit {
      client_broker = "TLS"
      in_cluster    = true
    }
  }

  configuration_info {
    arn      = aws_msk_configuration.this.arn
    revision = aws_msk_configuration.this.latest_revision
  }

  logging_info {
    broker_logs {
      cloudwatch_logs {
        enabled   = true
        log_group = aws_cloudwatch_log_group.broker.name
      }
    }
  }

  open_monitoring {
    prometheus {
      jmx_exporter {
        enabled_in_broker = var.enable_open_monitoring
      }

      node_exporter {
        enabled_in_broker = var.enable_open_monitoring
      }
    }
  }

  tags = merge(local.tags, { Name = "${var.name}-kafka" })
}

# ---------------------------------------------------------------------------
# Client policy
#
# Scoped to this cluster's topics and consumer groups rather than "*", so a
# compromised task cannot read every stream in the account.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "client" {
  statement {
    sid       = "ConnectToCluster"
    effect    = "Allow"
    actions   = ["kafka-cluster:Connect", "kafka-cluster:DescribeCluster"]
    resources = [aws_msk_cluster.this.arn]
  }

  statement {
    sid    = "UseTopics"
    effect = "Allow"

    actions = [
      "kafka-cluster:DescribeTopic",
      "kafka-cluster:DescribeTopicDynamicConfiguration",
      "kafka-cluster:ReadData",
      "kafka-cluster:WriteData",
      "kafka-cluster:CreateTopic",
    ]

    resources = ["arn:aws:kafka:*:*:topic/${aws_msk_cluster.this.cluster_name}/*"]
  }

  statement {
    sid    = "UseConsumerGroups"
    effect = "Allow"

    actions = [
      "kafka-cluster:AlterGroup",
      "kafka-cluster:DescribeGroup",
    ]

    resources = ["arn:aws:kafka:*:*:group/${aws_msk_cluster.this.cluster_name}/*"]
  }
}

resource "aws_iam_policy" "client" {
  name_prefix = "${substr(var.name, 0, 20)}-kafka-"
  description = "Produce to and consume from the ${var.name} Kafka cluster"
  policy      = data.aws_iam_policy_document.client.json

  tags = local.tags
}
