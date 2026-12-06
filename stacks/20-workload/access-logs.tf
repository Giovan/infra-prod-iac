# ---------------------------------------------------------------------------
# Load balancer access logs
#
# The stack shipped container logs, flow logs, database logs, cache logs and
# broker logs, and no record of the requests themselves. CloudWatch tells you
# the rate of 5xx; this tells you which request, from where, with what user
# agent, and how long the target took.
#
# The bucket lives in the stack rather than the alb module so that the module
# stays a load balancer and this stays a log destination.
# ---------------------------------------------------------------------------

data "aws_elb_service_account" "main" {
  count = var.enable_alb_access_logs && var.alb_log_delivery_use_elb_account ? 1 : 0
}

resource "aws_s3_bucket" "alb_logs" {
  count = var.enable_alb_access_logs ? 1 : 0

  bucket        = "${local.name_prefix}-alb-logs-${local.account_id}"
  force_destroy = var.alb_access_logs_force_destroy

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-alb-logs" })
}

resource "aws_s3_bucket_public_access_block" "alb_logs" {
  count = var.enable_alb_access_logs ? 1 : 0

  bucket = aws_s3_bucket.alb_logs[0].id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "alb_logs" {
  count = var.enable_alb_access_logs ? 1 : 0

  bucket = aws_s3_bucket.alb_logs[0].id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# SSE-S3 rather than the workload KMS key: the log delivery path has no way to
# be granted use of a customer-managed key without also making that key usable
# by a service principal with no source condition worth writing.
resource "aws_s3_bucket_server_side_encryption_configuration" "alb_logs" {
  count = var.enable_alb_access_logs ? 1 : 0

  bucket = aws_s3_bucket.alb_logs[0].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }

    bucket_key_enabled = true
  }
}

# Access logs are the largest thing this stack writes to S3, and almost all of
# their value is in the first few weeks.
resource "aws_s3_bucket_lifecycle_configuration" "alb_logs" {
  count = var.enable_alb_access_logs ? 1 : 0

  bucket = aws_s3_bucket.alb_logs[0].id

  rule {
    id     = "expire-access-logs"
    status = "Enabled"

    filter {}

    # S3 rejects a rule whose expiration is not later than its transition, and
    # STANDARD_IA bills a 30-day minimum per object regardless of when it is
    # deleted. So the transition only exists when the logs are kept long enough
    # for it to save anything — with a 14-day retention, as development uses,
    # tiering would be both invalid and more expensive.
    dynamic "transition" {
      for_each = var.alb_access_logs_retention_days > var.alb_access_logs_transition_days ? [1] : []

      content {
        days          = var.alb_access_logs_transition_days
        storage_class = "STANDARD_IA"
      }
    }

    expiration {
      days = var.alb_access_logs_retention_days
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "alb_logs" {
  count = var.enable_alb_access_logs ? 1 : 0

  # In regions enabled before August 2022, including us-east-2 and us-west-2,
  # ALB delivers logs as a per-region AWS-owned account rather than as a service
  # principal. Newer regions do the opposite, so both statements are here and
  # alb_log_delivery_use_elb_account picks which one applies.
  dynamic "statement" {
    for_each = var.alb_log_delivery_use_elb_account ? [1] : []

    content {
      sid       = "AllowElbAccountToWrite"
      effect    = "Allow"
      actions   = ["s3:PutObject"]
      resources = ["${aws_s3_bucket.alb_logs[0].arn}/*"]

      principals {
        type        = "AWS"
        identifiers = [data.aws_elb_service_account.main[0].arn]
      }
    }
  }

  statement {
    sid       = "AllowLogDeliveryToWrite"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.alb_logs[0].arn}/*"]

    principals {
      type        = "Service"
      identifiers = ["logdelivery.elasticloadbalancing.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.alb_logs[0].arn, "${aws_s3_bucket.alb_logs[0].arn}/*"]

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

resource "aws_s3_bucket_policy" "alb_logs" {
  count = var.enable_alb_access_logs ? 1 : 0

  bucket = aws_s3_bucket.alb_logs[0].id
  policy = data.aws_iam_policy_document.alb_logs[0].json

  depends_on = [aws_s3_bucket_public_access_block.alb_logs]
}
