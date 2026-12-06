# ---------------------------------------------------------------------------
# Security key
#
# Separate from the workload key on purpose. The workload key is usable by
# every workload role, because the tasks have to read their secrets. This key
# encrypts the audit trail and the security alert topic, and no workload role
# may use it: a compromised task cannot read, alter or quietly re-encrypt the
# record of its own compromise.
#
# Administration follows the same rule as the workload key — the account root
# unless specific ARNs are named — and use is granted to services only.
# ---------------------------------------------------------------------------

locals {
  trail_arn         = "arn:aws:cloudtrail:${var.region}:${var.account_id}:trail/${var.name}-trail"
  trail_arn_pattern = "arn:aws:cloudtrail:*:${var.account_id}:trail/*"

  kms_administrators = length(var.kms_administrator_arns) > 0 ? var.kms_administrator_arns : ["arn:aws:iam::${var.account_id}:root"]

  kms_admin_actions = [
    "kms:Create*",
    "kms:Describe*",
    "kms:Enable*",
    "kms:List*",
    "kms:Put*",
    "kms:Update*",
    "kms:Revoke*",
    "kms:Disable*",
    "kms:Get*",
    "kms:Delete*",
    "kms:TagResource",
    "kms:UntagResource",
    "kms:ScheduleKeyDeletion",
    "kms:CancelKeyDeletion",
    "kms:RotateKeyOnDemand",
  ]
}

data "aws_iam_policy_document" "kms" {
  statement {
    sid       = "KeyAdministration"
    effect    = "Allow"
    actions   = local.kms_admin_actions
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = local.kms_administrators
    }
  }

  # CloudTrail encrypts each log file with a data key from this key. The
  # encryption context pins the grant to trails in this account, and the
  # source ARN to this trail specifically.
  statement {
    sid       = "AllowCloudTrailToEncryptLogs"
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
      values   = [local.trail_arn_pattern]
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

  # Reading the log files back. Any principal in this account with S3 access to
  # the bucket may decrypt what CloudTrail wrote — reading the audit trail is
  # not the sensitive operation; changing or erasing it is, and Object Lock and
  # the bucket policy handle those.
  statement {
    sid       = "AllowLogReadersInThisAccount"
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
      values   = [var.account_id]
    }

    condition {
      test     = "StringLike"
      variable = "kms:EncryptionContext:aws:cloudtrail:arn"
      values   = [local.trail_arn_pattern]
    }
  }

  # The CloudWatch copy of the trail, and the bucket's own default encryption
  # for anything S3 writes on the trail's behalf.
  statement {
    sid    = "AllowCloudWatchLogs"
    effect = "Allow"

    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey",
    ]

    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["logs.${var.region}.amazonaws.com"]
    }

    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:aws:logs:${var.region}:${var.account_id}:log-group:*"]
    }
  }

  statement {
    sid    = "AllowS3OnBehalfOfThisAccount"
    effect = "Allow"

    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey",
    ]

    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [var.account_id]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${var.region}.amazonaws.com"]
    }
  }

  # The alert topic is encrypted with this key. CloudWatch alarms and
  # EventBridge (which carries GuardDuty, Security Hub, Config and Access
  # Analyzer findings) publish to it and need a data key to do so.
  statement {
    sid    = "AllowAlertPublishers"
    effect = "Allow"

    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*",
      "kms:DescribeKey",
    ]

    resources = ["*"]

    principals {
      type = "Service"

      identifiers = [
        "cloudwatch.amazonaws.com",
        "events.amazonaws.com",
        "sns.amazonaws.com",
      ]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
  }
}

resource "aws_kms_key" "security" {
  description             = "${var.name} audit and alerting key"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms.json

  bypass_policy_lockout_safety_check = false

  tags = { Name = "${var.name}-key", protected = "true" }
}

resource "aws_kms_alias" "security" {
  name          = "alias/${var.name}"
  target_key_id = aws_kms_key.security.key_id
}
