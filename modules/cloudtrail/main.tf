# ---------------------------------------------------------------------------
# CloudTrail
#
# The record of who did what. Everything else in this repo assumes it exists:
# the bastion transcript shows what was typed in a session, but only CloudTrail
# says who asked for the session; the KMS key policy decides who may decrypt,
# but only CloudTrail says who tried.
#
# Two copies of every event. The S3 copy is the record — encrypted, validated,
# and under Object Lock so that it cannot be erased by whoever it incriminates.
# The CloudWatch Logs copy is for alarming: metric filters below turn root
# usage, policy changes and attempts to switch the trail off into pages.
#
# An account trail can be stopped by an administrator of the account. That is
# why docs/SECURITY.md also asks for an organization trail: this one is defence
# in depth and the fast alarm path, not the last line.
# ---------------------------------------------------------------------------

locals {
  tags = merge(var.tags, { module = "cloudtrail" })

  trail_name = "${var.name}-trail"

  # The trail's ARN is deterministic, and the bucket and key policies need it
  # before the trail exists.
  trail_arn = "arn:aws:cloudtrail:${var.region}:${var.account_id}:trail/${local.trail_name}"

  bucket_name = "${var.name}-cloudtrail-${var.account_id}"

  object_lock = var.object_lock_mode != null

  # S3 refuses an expiration shorter than the lock, so expiry is whichever is
  # longer.
  expiration_days = max(var.s3_retention_days, local.object_lock ? var.object_lock_days : 0)
}

# ---------------------------------------------------------------------------
# Log bucket
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "this" {
  bucket = local.bucket_name

  # Object Lock can only be switched on at creation, and it implies versioning.
  object_lock_enabled = local.object_lock

  # Never: the point of this bucket is that its contents outlive any decision
  # to remove them quickly.
  force_destroy = false

  tags = merge(local.tags, { Name = local.bucket_name, protected = "true" })
}

resource "aws_s3_bucket_versioning" "this" {
  bucket = aws_s3_bucket.this.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_object_lock_configuration" "this" {
  count = local.object_lock ? 1 : 0

  bucket = aws_s3_bucket.this.id

  rule {
    default_retention {
      mode = var.object_lock_mode
      days = var.object_lock_days
    }
  }

  # After the policy on purpose: the policy denies changing this setting to
  # everyone except lock_administrator_arn_patterns, and the role applying
  # this must already be excepted when the call is made.
  depends_on = [aws_s3_bucket_versioning.this, aws_s3_bucket_policy.this]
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

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }

    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    id     = "archive-then-expire"
    status = "Enabled"

    filter {}

    # Audit logs are written once and read rarely. Glacier Instant Retrieval
    # keeps them retrievable in milliseconds at a fraction of the price.
    transition {
      days          = 90
      storage_class = "GLACIER_IR"
    }

    expiration {
      days = local.expiration_days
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
    sid       = "AWSCloudTrailAclCheck"
    effect    = "Allow"
    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.this.arn]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }

  statement {
    sid       = "AWSCloudTrailWrite"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.this.arn}/AWSLogs/${var.account_id}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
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

  dynamic "statement" {
    for_each = var.deny_bucket_deletion ? [1] : []

    content {
      sid       = "DenyBucketDeletion"
      effect    = "Deny"
      actions   = ["s3:DeleteBucket", "s3:DeleteBucketPolicy"]
      resources = [aws_s3_bucket.this.arn]

      principals {
        type        = "AWS"
        identifiers = ["*"]
      }
    }
  }

  # The default retention may only be changed by the roles that run Terraform.
  # Not denied to everyone: the setting has to be written once, by this very
  # configuration, and a blanket deny applied first makes that impossible —
  # which is exactly what happened on the first apply. Objects already written
  # keep their retention whatever happens to the default.
  dynamic "statement" {
    for_each = var.deny_bucket_deletion && local.object_lock && length(var.lock_administrator_arn_patterns) > 0 ? [1] : []

    content {
      sid       = "DenyWeakeningObjectLock"
      effect    = "Deny"
      actions   = ["s3:PutBucketObjectLockConfiguration"]
      resources = [aws_s3_bucket.this.arn]

      principals {
        type        = "AWS"
        identifiers = ["*"]
      }

      condition {
        test     = "ArnNotLike"
        variable = "aws:PrincipalArn"
        values   = var.lock_administrator_arn_patterns
      }
    }
  }
}

resource "aws_s3_bucket_policy" "this" {
  bucket = aws_s3_bucket.this.id
  policy = data.aws_iam_policy_document.bucket.json

  depends_on = [aws_s3_bucket_public_access_block.this]
}

# ---------------------------------------------------------------------------
# CloudWatch Logs copy, for alarming
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "this" {
  name              = "/aws/cloudtrail/${var.name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = local.tags
}

data "aws_iam_policy_document" "delivery_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }
}

resource "aws_iam_role" "delivery" {
  name_prefix        = "${substr(var.name, 0, 20)}-trail-logs-"
  description        = "Lets CloudTrail write the ${local.trail_name} events into CloudWatch Logs"
  assume_role_policy = data.aws_iam_policy_document.delivery_assume.json

  tags = local.tags
}

data "aws_iam_policy_document" "delivery" {
  statement {
    sid       = "WriteTrailEvents"
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.this.arn}:log-stream:*"]
  }
}

resource "aws_iam_role_policy" "delivery" {
  name   = "write-trail-events"
  role   = aws_iam_role.delivery.id
  policy = data.aws_iam_policy_document.delivery.json
}

# ---------------------------------------------------------------------------
# The trail
# ---------------------------------------------------------------------------

resource "aws_cloudtrail" "this" {
  name           = local.trail_name
  s3_bucket_name = aws_s3_bucket.this.id
  kms_key_id     = var.kms_key_arn

  # One trail, every region, including the global services (IAM, STS) that
  # only report into us-east-2. An attacker who prefers a region nobody watches
  # still lands in this bucket.
  is_multi_region_trail         = true
  include_global_service_events = true

  # Each delivered file is hashed and the hashes signed, so a file that has
  # been altered or removed is detectable with `aws cloudtrail validate-logs`.
  enable_log_file_validation = true
  enable_logging             = true

  cloud_watch_logs_group_arn = "${aws_cloudwatch_log_group.this.arn}:*"
  cloud_watch_logs_role_arn  = aws_iam_role.delivery.arn

  advanced_event_selector {
    name = "Management events"

    field_selector {
      field  = "eventCategory"
      equals = ["Management"]
    }
  }

  dynamic "advanced_event_selector" {
    for_each = length(var.s3_data_event_bucket_arns) > 0 ? [1] : []

    content {
      name = "Object-level events on the named buckets"

      field_selector {
        field  = "eventCategory"
        equals = ["Data"]
      }

      field_selector {
        field  = "resources.type"
        equals = ["AWS::S3::Object"]
      }

      field_selector {
        field       = "resources.ARN"
        starts_with = [for arn in var.s3_data_event_bucket_arns : "${arn}/"]
      }
    }
  }

  tags = merge(local.tags, { Name = local.trail_name, protected = "true" })

  # The bucket policy must accept the trail before the trail tries to write,
  # or CloudTrail refuses to create it.
  depends_on = [aws_s3_bucket_policy.this, aws_iam_role_policy.delivery]
}
