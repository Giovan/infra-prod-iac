# ---------------------------------------------------------------------------
# AWS Config
#
# CloudTrail records events; Config records state, and re-evaluates it against
# rules whenever it changes. The difference matters for the questions that come
# after an incident: not "who opened port 5432" but "what did every security
# group look like at 03:14 on Tuesday", and "which of our rules was that
# already breaking".
#
# Security Hub's own controls also need the recorder running — most of them
# are Config rules underneath — so this module is a prerequisite for that one.
# ---------------------------------------------------------------------------

locals {
  tags = merge(var.tags, { module = "aws-config" })

  bucket_name = "${var.name}-config-${var.account_id}"

  alarm_actions = var.alert_topic_arn == null ? [] : [var.alert_topic_arn]
}

# The service-linked role is the supported way to run the recorder: AWS owns
# its permissions and keeps them current as resource types are added. It can
# exist only once per account — if the console has already created it, import
# it rather than fighting the error.
resource "aws_iam_service_linked_role" "config" {
  aws_service_name = "config.amazonaws.com"
  description      = "Lets AWS Config read resource configuration in this account"

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Delivery bucket
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "this" {
  bucket        = local.bucket_name
  force_destroy = false

  tags = merge(local.tags, { Name = local.bucket_name })
}

resource "aws_s3_bucket_versioning" "this" {
  bucket = aws_s3_bucket.this.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket = aws_s3_bucket.this.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# SSE-S3 rather than the security key: configuration history is not secret
# material, and the delivery path is simpler without a key grant to reason
# about.
resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }

    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    id     = "expire"
    status = "Enabled"

    filter {}

    expiration {
      days = var.bucket_retention_days
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.this]
}

data "aws_iam_policy_document" "bucket" {
  statement {
    sid       = "AWSConfigBucketPermissionsCheck"
    effect    = "Allow"
    actions   = ["s3:GetBucketAcl", "s3:ListBucket"]
    resources = [aws_s3_bucket.this.arn]

    principals {
      type        = "Service"
      identifiers = ["config.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceAccount"
      values   = [var.account_id]
    }
  }

  statement {
    sid       = "AWSConfigBucketDelivery"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.this.arn}/AWSLogs/${var.account_id}/Config/*"]

    principals {
      type        = "Service"
      identifiers = ["config.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceAccount"
      values   = [var.account_id]
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.this.arn, "${aws_s3_bucket.this.arn}/*"]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "this" {
  bucket = aws_s3_bucket.this.id
  policy = data.aws_iam_policy_document.bucket.json

  depends_on = [aws_s3_bucket_public_access_block.this]
}

# ---------------------------------------------------------------------------
# Recorder and delivery
# ---------------------------------------------------------------------------

resource "aws_config_configuration_recorder" "this" {
  name     = "${var.name}-recorder"
  role_arn = aws_iam_service_linked_role.config.arn

  recording_group {
    all_supported = true

    # IAM and other global resources report into exactly one region. This is
    # the home region, so it is the one.
    include_global_resource_types = true
  }
}

resource "aws_config_delivery_channel" "this" {
  name           = "${var.name}-delivery"
  s3_bucket_name = aws_s3_bucket.this.id

  snapshot_delivery_properties {
    delivery_frequency = var.snapshot_delivery_frequency
  }

  depends_on = [aws_config_configuration_recorder.this, aws_s3_bucket_policy.this]
}

resource "aws_config_configuration_recorder_status" "this" {
  name       = aws_config_configuration_recorder.this.name
  is_enabled = true

  depends_on = [aws_config_delivery_channel.this]
}

# ---------------------------------------------------------------------------
# Rules
# ---------------------------------------------------------------------------

resource "aws_config_config_rule" "this" {
  for_each = var.rules

  name        = "${var.name}-${each.key}"
  description = "Managed rule ${each.value.identifier}"

  source {
    owner             = "AWS"
    source_identifier = each.value.identifier
  }

  input_parameters = each.value.input_parameters

  tags = local.tags

  # Rules cannot be created before the recorder exists.
  depends_on = [aws_config_configuration_recorder_status.this]
}

# ---------------------------------------------------------------------------
# Compliance changes to the alert topic
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_event_rule" "noncompliant" {
  count = var.enable_alerts ? 1 : 0

  name        = "${var.name}-config-noncompliant"
  description = "A Config rule flipped to NON_COMPLIANT"

  event_pattern = jsonencode({
    source      = ["aws.config"]
    detail-type = ["Config Rules Compliance Change"]
    detail = {
      messageType = ["ComplianceChangeNotification"]
      newEvaluationResult = {
        complianceType = ["NON_COMPLIANT"]
      }
    }
  })

  tags = local.tags
}

resource "aws_cloudwatch_event_target" "noncompliant" {
  count = var.enable_alerts ? 1 : 0

  rule = aws_cloudwatch_event_rule.noncompliant[0].name
  arn  = var.alert_topic_arn

  input_transformer {
    input_paths = {
      rule     = "$.detail.configRuleName"
      resource = "$.detail.resourceId"
      type     = "$.detail.resourceType"
      region   = "$.detail.awsRegion"
      account  = "$.detail.awsAccountId"
    }

    input_template = <<-EOT
      "AWS Config: <rule> is NON_COMPLIANT"
      ""
      "Resource: <type> <resource>"
      "Account:  <account> (<region>)"
      ""
      "https://<region>.console.aws.amazon.com/config/home?region=<region>#/rules/details?configRuleName=<rule>"
    EOT
  }
}
