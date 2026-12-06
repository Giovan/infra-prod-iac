# ---------------------------------------------------------------------------
# Proactive observability and AI troubleshooting assistant: proof of concept
#
# The pipeline from the vendor proposal, built on this account's own log
# sources (the ECS applications; there is no Elastic Beanstalk here):
#
#   app log groups -> EventBridge Scheduler (5 min) -> collector Lambda
#   (Logs Insights) -> Bedrock + Guardrails -> alert writer Lambda -> DynamoDB
#   -> read-only API (API Gateway, x-api-key) -> the custom dashboard
#
#   Proposal name                      Here
#   UrbaniTelemetryCollectorFn         <prefix>-obs-collector
#   UrbaniAlertWriterFn                <prefix>-obs-writer
#   UrbaniAlerts (DynamoDB)            <prefix>-obs-alerts, GSI anomaly_type-index
#   urbani-dpi-guardrail-v1            urbani-dpi-guardrail-v1 (name kept)
#   API Gateway /logs/latest           <prefix>-obs-api, stage v1
#   UrbaniCollectorExecutionRole       <prefix>-obs-collector (IAM role)
#
# Names carry the platform prefix like every other stack here, so a later
# deployment of the vendor's own stack into this account would not collide
# with the proof of concept, and `make obs-destroy` removes all of it.
#
#   make obs-apply ENV=qa
# ---------------------------------------------------------------------------

locals {
  platform  = data.terraform_remote_state.platform.outputs.platform
  name      = "${local.platform.name_prefix}-obs"
  region    = local.platform.region
  account   = local.platform.account_id
  partition = data.aws_partition.current.partition

  common_tags = merge(var.tags, {
    project     = local.platform.project
    environment = local.platform.environment
    managed_by  = "terraform"
    stack       = "38-observability-poc"
  })

  # The application log groups: what the ecs-service module writes as
  # /aws/ecs/<prefix>-<app>/app, discovered at run time so a new application
  # needs no change here. An explicit var.log_groups list replaces discovery.
  log_group_prefix = coalesce(var.log_group_prefix, "/aws/ecs/${local.platform.name_prefix}-")
  log_group_arns = distinct(concat(
    ["arn:${local.partition}:logs:${local.region}:${local.account}:log-group:${local.log_group_prefix}*"],
    [for g in var.log_groups : "arn:${local.partition}:logs:${local.region}:${local.account}:log-group:${g}"],
  ))
  log_group_stream_arns = [for a in local.log_group_arns : "${a}:*"]

  log_retention_days = coalesce(var.log_retention_days, local.platform.log_retention_days)
  alarm_actions      = local.platform.alert_topic_arn == null ? [] : [local.platform.alert_topic_arn]

  # Bedrock: an inference profile id (us.<model>) routes to the foundation
  # model in several regions, and InvokeModel has to be allowed on the profile
  # and on every regional copy of the model it can route to.
  models = distinct([for m in [var.model_id, var.fallback_model_id] : m if m != null && m != ""])
  foundation_model_ids = distinct([
    for m in local.models : try(regex("^(?:us|eu|apac|global|jp|au|ca|us-gov)\\.(.+)$", m)[0], m)
  ])
  bedrock_model_arns = concat(
    [for id in local.foundation_model_ids : "arn:${local.partition}:bedrock:*::foundation-model/${id}"],
    [for m in local.models : "arn:${local.partition}:bedrock:${local.region}:${local.account}:inference-profile/${m}"],
  )

  metric_namespace = "UrbaniObservabilityPOC"
}

# ---------------------------------------------------------------------------
# Encryption at rest: one key for the alerts table and the functions' logs.
# Its own key rather than the platform's, so the proof of concept can be
# destroyed without touching anything the platform depends on.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "kms" {
  statement {
    sid       = "AccountAdministration"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account}:root"]
    }
  }

  statement {
    sid = "CloudWatchLogs"
    actions = [
      "kms:Encrypt*",
      "kms:Decrypt*",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:Describe*",
    ]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["logs.${local.region}.amazonaws.com"]
    }

    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:${local.partition}:logs:${local.region}:${local.account}:log-group:/aws/lambda/${local.name}-*"]
    }
  }
}

resource "aws_kms_key" "this" {
  description             = "${local.name}: alerts table and function logs"
  deletion_window_in_days = 7
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms.json

  tags = merge(local.common_tags, { Name = local.name })
}

resource "aws_kms_alias" "this" {
  name          = "alias/${local.name}"
  target_key_id = aws_kms_key.this.key_id
}

# What every function role needs to read or write the table through that key.
data "aws_iam_policy_document" "table_encryption" {
  statement {
    sid = "TableEncryption"
    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey",
    ]
    resources = [aws_kms_key.this.arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["dynamodb.${local.region}.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

# ---------------------------------------------------------------------------
# Alert storage (proposal step 7)
#
# PK service_id, SK timestamp (ISO 8601 UTC, so a range query is a time
# range), GSI anomaly_type-index for "every DNS failure this week". On-demand
# capacity: the write rate is at most a few items per five minutes. TTL is
# on the expires_at attribute; the writer sets it from alert_ttl_days, and
# with 0 nothing ever expires.
# ---------------------------------------------------------------------------

resource "aws_dynamodb_table" "alerts" {
  name         = "${local.name}-alerts"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "service_id"
  range_key    = "timestamp"

  attribute {
    name = "service_id"
    type = "S"
  }

  attribute {
    name = "timestamp"
    type = "S"
  }

  attribute {
    name = "anomaly_type"
    type = "S"
  }

  global_secondary_index {
    name            = "anomaly_type-index"
    projection_type = "ALL"

    key_schema {
      attribute_name = "anomaly_type"
      key_type       = "HASH"
    }

    key_schema {
      attribute_name = "timestamp"
      key_type       = "RANGE"
    }
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.this.arn
  }

  point_in_time_recovery {
    enabled = var.point_in_time_recovery
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  deletion_protection_enabled = false

  tags = merge(local.common_tags, { Name = "${local.name}-alerts" })
}
