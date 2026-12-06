# ---------------------------------------------------------------------------
# Organization-wide detection
#
# The account baseline in stacks/15-account-security is fast and local, and an
# administrator of that account can turn it off. Everything here is the copy
# that administrator cannot reach: a trail owned by the management account and
# written to a bucket in an account nobody logs in to, and a delegated
# administrator for GuardDuty and Security Hub that enables them in every
# member — including accounts that do not exist yet.
# ---------------------------------------------------------------------------

locals {
  common_tags = merge(var.tags, {
    managed_by = "terraform"
    stack      = "40-organization-guardrails"
  })

  management_account_id = data.aws_caller_identity.management.account_id
  organization_id       = data.aws_organizations_organization.this.id

  trail_name = "urbani-organization-trail"
  trail_arn  = "arn:aws:cloudtrail:${var.home_region}:${local.management_account_id}:trail/${local.trail_name}"

  trail_bucket_name = "urbani-organization-trail-${var.log_archive_account_id}"
}

# ---------------------------------------------------------------------------
# Log archive: the key and the bucket
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "trail_key" {
  count = var.enable_organization_trail ? 1 : 0

  statement {
    sid    = "KeyAdministrationByLogArchive"
    effect = "Allow"

    actions = [
      "kms:Create*", "kms:Describe*", "kms:Enable*", "kms:List*", "kms:Put*",
      "kms:Update*", "kms:Revoke*", "kms:Disable*", "kms:Get*", "kms:Delete*",
      "kms:TagResource", "kms:UntagResource", "kms:ScheduleKeyDeletion",
      "kms:CancelKeyDeletion", "kms:RotateKeyOnDemand",
    ]

    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.log_archive_account_id}:root"]
    }
  }

  statement {
    sid       = "AllowOrganizationTrailToEncrypt"
    effect    = "Allow"
    actions   = ["kms:GenerateDataKey*"]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }

    condition {
      test     = "StringLike"
      variable = "kms:EncryptionContext:aws:cloudtrail:arn"
      values   = ["arn:aws:cloudtrail:*:${local.management_account_id}:trail/*"]
    }
  }

  statement {
    sid       = "AllowCloudTrailToDescribeKey"
    effect    = "Allow"
    actions   = ["kms:DescribeKey"]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
  }

  # Only the security accounts read the organization trail. A workload account
  # cannot decrypt the record of its own activity.
  statement {
    sid       = "AllowSecurityAccountsToRead"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:ReEncryptFrom"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [var.log_archive_account_id, var.audit_account_id]
    }

    condition {
      test     = "StringLike"
      variable = "kms:EncryptionContext:aws:cloudtrail:arn"
      values   = ["arn:aws:cloudtrail:*:${local.management_account_id}:trail/*"]
    }
  }
}

resource "aws_kms_key" "trail" {
  count    = var.enable_organization_trail ? 1 : 0
  provider = aws.log_archive

  description             = "Organization trail key"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.trail_key[0].json

  tags = { Name = "urbani-organization-trail", protected = "true" }
}

resource "aws_kms_alias" "trail" {
  count    = var.enable_organization_trail ? 1 : 0
  provider = aws.log_archive

  name          = "alias/urbani-organization-trail"
  target_key_id = aws_kms_key.trail[0].key_id
}

resource "aws_s3_bucket" "trail" {
  count    = var.enable_organization_trail ? 1 : 0
  provider = aws.log_archive

  bucket              = local.trail_bucket_name
  object_lock_enabled = true
  force_destroy       = false

  tags = { Name = local.trail_bucket_name, protected = "true" }
}

resource "aws_s3_bucket_versioning" "trail" {
  count    = var.enable_organization_trail ? 1 : 0
  provider = aws.log_archive

  bucket = aws_s3_bucket.trail[0].id

  versioning_configuration {
    status = "Enabled"
  }
}

# COMPLIANCE, unconditionally. This is the copy of the record that exists so
# that nobody — not a workload administrator, not the management account, not
# the root user of the log archive — can erase it before it ages out.
resource "aws_s3_bucket_object_lock_configuration" "trail" {
  count    = var.enable_organization_trail ? 1 : 0
  provider = aws.log_archive

  bucket = aws_s3_bucket.trail[0].id

  rule {
    default_retention {
      mode = "COMPLIANCE"
      days = var.trail_object_lock_days
    }
  }

  # After the policy: the role setting this must already be excepted from the deny.
  depends_on = [aws_s3_bucket_versioning.trail, aws_s3_bucket_policy.trail]
}

resource "aws_s3_bucket_public_access_block" "trail" {
  count    = var.enable_organization_trail ? 1 : 0
  provider = aws.log_archive

  bucket = aws_s3_bucket.trail[0].id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "trail" {
  count    = var.enable_organization_trail ? 1 : 0
  provider = aws.log_archive

  bucket = aws_s3_bucket.trail[0].id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "trail" {
  count    = var.enable_organization_trail ? 1 : 0
  provider = aws.log_archive

  bucket = aws_s3_bucket.trail[0].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.trail[0].arn
    }

    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "trail" {
  count    = var.enable_organization_trail ? 1 : 0
  provider = aws.log_archive

  bucket = aws_s3_bucket.trail[0].id

  rule {
    id     = "archive-then-expire"
    status = "Enabled"

    filter {}

    transition {
      days          = 90
      storage_class = "GLACIER_IR"
    }

    expiration {
      days = max(730, var.trail_object_lock_days)
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.trail]
}

# An organization trail writes under two prefixes: the management account's
# own, and the organization id's for every member.
data "aws_iam_policy_document" "trail_bucket" {
  count = var.enable_organization_trail ? 1 : 0

  statement {
    sid       = "AWSCloudTrailAclCheck"
    effect    = "Allow"
    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.trail[0].arn]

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
    sid     = "AWSCloudTrailWrite"
    effect  = "Allow"
    actions = ["s3:PutObject"]

    resources = [
      "${aws_s3_bucket.trail[0].arn}/AWSLogs/${local.management_account_id}/*",
      "${aws_s3_bucket.trail[0].arn}/AWSLogs/${local.organization_id}/*",
    ]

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
    resources = [aws_s3_bucket.trail[0].arn, "${aws_s3_bucket.trail[0].arn}/*"]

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

  statement {
    sid       = "DenyBucketDeletion"
    effect    = "Deny"
    actions   = ["s3:DeleteBucket", "s3:DeleteBucketPolicy"]
    resources = [aws_s3_bucket.trail[0].arn]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
  }

  # Only the role this stack assumes in Log Archive may change the default
  # retention. A blanket deny would stop this very configuration from setting
  # it — the mistake the account baseline made on its first apply.
  statement {
    sid       = "DenyWeakeningObjectLock"
    effect    = "Deny"
    actions   = ["s3:PutBucketObjectLockConfiguration"]
    resources = [aws_s3_bucket.trail[0].arn]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = ["arn:aws:iam::${var.log_archive_account_id}:role/${var.organization_access_role_name}"]
    }
  }
}

resource "aws_s3_bucket_policy" "trail" {
  count    = var.enable_organization_trail ? 1 : 0
  provider = aws.log_archive

  bucket = aws_s3_bucket.trail[0].id
  policy = data.aws_iam_policy_document.trail_bucket[0].json

  depends_on = [aws_s3_bucket_public_access_block.trail]
}

# ---------------------------------------------------------------------------
# The organization trail, owned by the management account
# ---------------------------------------------------------------------------

resource "aws_cloudtrail" "organization" {
  count = var.enable_organization_trail ? 1 : 0

  name           = local.trail_name
  s3_bucket_name = aws_s3_bucket.trail[0].id
  kms_key_id     = aws_kms_key.trail[0].arn

  is_organization_trail         = true
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true
  enable_logging                = true

  advanced_event_selector {
    name = "Management events, every account"

    field_selector {
      field  = "eventCategory"
      equals = ["Management"]
    }
  }

  tags = { Name = local.trail_name, protected = "true" }

  depends_on = [aws_s3_bucket_policy.trail, terraform_data.management_guard]
}

# ---------------------------------------------------------------------------
# GuardDuty: the audit account administers every member
# ---------------------------------------------------------------------------

resource "aws_guardduty_organization_admin_account" "audit" {
  count = var.enable_guardduty_delegation ? 1 : 0

  admin_account_id = var.audit_account_id

  depends_on = [terraform_data.management_guard]
}

resource "aws_guardduty_detector" "audit" {
  count    = var.enable_guardduty_delegation ? 1 : 0
  provider = aws.audit

  enable                       = true
  finding_publishing_frequency = "FIFTEEN_MINUTES"

  tags = { Name = "urbani-audit-guardduty", protected = "true" }

  depends_on = [aws_guardduty_organization_admin_account.audit]
}

# ALL, not NEW: existing members are enabled too, and an account that later
# joins the organization is enabled the moment it arrives.
resource "aws_guardduty_organization_configuration" "this" {
  count    = var.enable_guardduty_delegation ? 1 : 0
  provider = aws.audit

  detector_id                      = aws_guardduty_detector.audit[0].id
  auto_enable_organization_members = "ALL"
}

resource "aws_guardduty_organization_configuration_feature" "this" {
  for_each = var.enable_guardduty_delegation ? toset(["S3_DATA_EVENTS", "EBS_MALWARE_PROTECTION", "RDS_LOGIN_EVENTS"]) : toset([])
  provider = aws.audit

  detector_id = aws_guardduty_detector.audit[0].id
  name        = each.value
  auto_enable = "ALL"

  depends_on = [aws_guardduty_organization_configuration.this]
}

resource "aws_guardduty_organization_configuration_feature" "runtime" {
  count    = var.enable_guardduty_delegation ? 1 : 0
  provider = aws.audit

  detector_id = aws_guardduty_detector.audit[0].id
  name        = "RUNTIME_MONITORING"
  auto_enable = "ALL"

  additional_configuration {
    name        = "ECS_FARGATE_AGENT_MANAGEMENT"
    auto_enable = "ALL"
  }

  depends_on = [aws_guardduty_organization_configuration.this]
}

# ---------------------------------------------------------------------------
# Security Hub: the audit account aggregates every member and every region
# ---------------------------------------------------------------------------

resource "aws_securityhub_organization_admin_account" "audit" {
  count = var.enable_security_hub_delegation ? 1 : 0

  admin_account_id = var.audit_account_id

  depends_on = [terraform_data.management_guard]
}

resource "aws_securityhub_account" "audit" {
  count    = var.enable_security_hub_delegation ? 1 : 0
  provider = aws.audit

  enable_default_standards  = true
  auto_enable_controls      = true
  control_finding_generator = "SECURITY_CONTROL"

  depends_on = [aws_securityhub_organization_admin_account.audit]
}

resource "aws_securityhub_organization_configuration" "this" {
  count    = var.enable_security_hub_delegation ? 1 : 0
  provider = aws.audit

  auto_enable           = true
  auto_enable_standards = "DEFAULT"

  depends_on = [aws_securityhub_account.audit]
}

resource "aws_securityhub_finding_aggregator" "this" {
  count    = var.enable_security_hub_delegation ? 1 : 0
  provider = aws.audit

  linking_mode = "ALL_REGIONS"

  depends_on = [aws_securityhub_account.audit]
}

# ---------------------------------------------------------------------------
# Config: one aggregated view of every account's configuration
# ---------------------------------------------------------------------------

resource "aws_organizations_delegated_administrator" "config" {
  count = var.enable_config_aggregator ? 1 : 0

  account_id        = var.audit_account_id
  service_principal = "config.amazonaws.com"

  depends_on = [terraform_data.management_guard]
}

data "aws_iam_policy_document" "aggregator_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["config.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "aggregator" {
  count    = var.enable_config_aggregator ? 1 : 0
  provider = aws.audit

  name               = "urbani-config-aggregator"
  description        = "Lets the Config aggregator read organization structure and member data"
  assume_role_policy = data.aws_iam_policy_document.aggregator_assume.json
}

resource "aws_iam_role_policy_attachment" "aggregator" {
  count    = var.enable_config_aggregator ? 1 : 0
  provider = aws.audit

  role       = aws_iam_role.aggregator[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSConfigRoleForOrganizations"
}

resource "aws_config_configuration_aggregator" "organization" {
  count    = var.enable_config_aggregator ? 1 : 0
  provider = aws.audit

  name = "urbani-organization"

  organization_aggregation_source {
    all_regions = true
    role_arn    = aws_iam_role.aggregator[0].arn
  }

  depends_on = [aws_organizations_delegated_administrator.config, aws_iam_role_policy_attachment.aggregator]
}
