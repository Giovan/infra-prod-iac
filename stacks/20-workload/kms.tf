# ---------------------------------------------------------------------------
# Workload key
#
# One customer-managed key covers logs, database storage, the database
# credential secrets and ECS Exec sessions. A single key keeps the grants
# reviewable; split it per data class if compliance demands it.
#
# The policy below is the part that makes it a key rather than a label. The
# AWS default key policy hands `kms:*` to the account root, which delegates
# every decision to IAM — and then a single over-broad IAM policy (a
# `kms:Decrypt` on "*", a SecretsManagerReadWrite on a human role) is all it
# takes to read a database password. Here the root keeps administration and
# nothing else. Using the key to encrypt or decrypt is granted explicitly, by
# who is asking and through which service, so IAM alone is never sufficient.
#
# Who needs to use the key, and the statement that lets them:
#
#   Roles this stack and the app stacks create   UseByWorkloadRoles
#     (task execution, task, bastion, ECS hosts)   matched by name, never listed
#   AWS services building infrastructure         UseThroughInfrastructureServices
#     (EBS volumes, RDS storage, cache, brokers)   via kms:ViaService — and
#                                                  deliberately not Secrets Manager
#   Secrets Manager, writing a secret            UseThroughSecretsManagerForWriting
#     (RDS creating a master credential)           encrypt and grant, never decrypt
#   Humans, from a laptop                        UseByOperators
#     (session channel, reading a credential)      permission sets and role
#                                                  patterns, empty by default
#   CloudWatch Logs                              AllowCloudWatchLogs
#   Alarm, budget and anomaly publishers         AllowAlertPublishers
#
# Secrets Manager gets encrypt but never decrypt. A read of a secret is a KMS
# decrypt *via* Secrets Manager, and letting every principal in the account do
# that would reopen exactly the hole this policy closes. A principal reads a
# secret only if it is a workload role or a listed operator.
# ---------------------------------------------------------------------------

locals {
  # The AWS-defined "key administrators" set: everything about the key, nothing
  # with the key. kms:Create* includes CreateGrant, which a determined admin can
  # use to grant themselves decrypt — administrators can always rewrite the
  # policy anyway. The control here is against over-broad *use* permissions,
  # which is the mistake that actually happens.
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

  kms_use_actions = [
    "kms:Encrypt",
    "kms:Decrypt",
    "kms:ReEncrypt*",
    "kms:GenerateDataKey*",
    "kms:DescribeKey",
  ]

  # Root by default, so any administrator in the account can manage the key and
  # nobody is locked out. Naming specific ARNs instead removes even that — do it
  # once you know exactly which role runs Terraform.
  kms_administrators = length(var.kms_administrator_arns) > 0 ? var.kms_administrator_arns : ["arn:aws:iam::${local.account_id}:root"]

  # Every role this repo creates — platform and app stacks alike — is named
  # <project>-<environment>-..., so one pattern covers all of them, including
  # roles in app stacks that do not exist yet. An assumed-role session presents
  # the role's ARN here, not the session's, which is what makes this work for
  # ECS tasks and the bastion.
  kms_workload_role_pattern = "arn:aws:iam::${local.account_id}:role/${local.name_prefix}-*"

  # Services that use the key to build infrastructure on behalf of whoever runs
  # Terraform: encrypted EBS volumes, RDS and DocumentDB storage, the cache, the
  # brokers. Each call arrives with the caller's identity plus the service it
  # came through, and the grant is the service's, not the caller's.
  kms_infrastructure_services = [
    for s in ["ec2", "rds", "elasticache", "kafka"] : "${s}.${var.region}.amazonaws.com"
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

  # The administrators need use-level access when provisioning infrastructure:
  # RDS validates kms:GenerateDataKey and kms:Encrypt on the caller before
  # CreateDBInstance even reaches the ViaService path. When the stack creates
  # its own key the caller has implicit creator access; with an existing key
  # (var.kms_key_arn) this grant is the replacement. It delegates through
  # root → IAM, so the caller still needs an IAM policy that allows kms:*.
  statement {
    sid       = "UseByAdministrators"
    effect    = "Allow"
    actions   = concat(local.kms_use_actions, ["kms:CreateGrant"])
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = local.kms_administrators
    }
  }

  statement {
    sid       = "UseByWorkloadRoles"
    effect    = "Allow"
    actions   = local.kms_use_actions
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalAccount"
      values   = [local.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:PrincipalArn"
      values   = [local.kms_workload_role_pattern]
    }
  }

  statement {
    sid    = "UseThroughInfrastructureServices"
    effect = "Allow"

    actions = concat(local.kms_use_actions, [
      "kms:CreateGrant",
      "kms:ListGrants",
      "kms:RevokeGrant",
    ])

    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [local.account_id]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = local.kms_infrastructure_services
    }
  }

  # Secrets Manager, write side only. RDS creates each database's master
  # credential as a Secrets Manager secret encrypted with this key, and that
  # creation — like any write of a secret — is a GenerateDataKey through
  # Secrets Manager on behalf of whoever ran the apply. Without this statement
  # the very first aws_db_instance fails on a KMS error.
  #
  # kms:Decrypt is deliberately absent. Writing a secret is not the sensitive
  # operation; reading one is, and reading stays with the two statements above.
  # kms:ReEncrypt* is absent for the same reason: re-encrypting under a key the
  # caller controls is a decrypt with extra steps.
  statement {
    sid    = "UseThroughSecretsManagerForWriting"
    effect = "Allow"

    actions = [
      "kms:Encrypt",
      "kms:GenerateDataKey*",
      "kms:DescribeKey",
      "kms:CreateGrant",
    ]

    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [local.account_id]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${var.region}.amazonaws.com"]
    }
  }

  # A service creating a grant for itself is how RDS and EC2 keep using the key
  # after the apply has finished. The condition stops the same statement being
  # used to grant an arbitrary principal.
  statement {
    sid       = "RestrictGrantsToAwsResources"
    effect    = "Deny"
    actions   = ["kms:CreateGrant"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "kms:GrantIsForAWSResource"
      values   = ["false"]
    }

    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = local.kms_administrators
    }
  }

  dynamic "statement" {
    for_each = length(local.kms_operator_arn_patterns) > 0 ? [1] : []

    content {
      sid    = "UseByOperators"
      effect = "Allow"

      # The client half of an encrypted session channel, and reading a database
      # credential from somewhere other than the bastion.
      actions = [
        "kms:Decrypt",
        "kms:GenerateDataKey*",
        "kms:DescribeKey",
      ]

      resources = ["*"]

      # Matched by pattern rather than listed as principals, for the same
      # reason UseByWorkloadRoles is: an Identity Center role carries a random
      # suffix the Principal element cannot wildcard, and that suffix changes
      # whenever the permission set is recreated. The patterns are built in
      # access.tf from kms_operator_permission_sets and
      # kms_operator_principal_arns.
      principals {
        type        = "AWS"
        identifiers = ["*"]
      }

      condition {
        test     = "StringEquals"
        variable = "aws:PrincipalAccount"
        values   = [local.account_id]
      }

      condition {
        test     = "ArnLike"
        variable = "aws:PrincipalArn"
        values   = local.kms_operator_arn_patterns
      }
    }
  }

  # CloudWatch Logs calls KMS as a service principal, not as an IAM role, so it
  # needs its own statement. The encryption context pins it to this account's
  # log groups.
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
      values   = ["arn:aws:logs:${var.region}:${local.account_id}:log-group:*"]
    }
  }
}

resource "aws_kms_key" "this" {
  count = var.kms_key_arn == null ? 1 : 0

  description             = "${local.name_prefix} workload key"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_alerting.json

  # Left at the default of false on purpose: KMS then refuses a policy under
  # which the caller could no longer change the policy, which is the check
  # that turns a typo in kms_administrator_arns into an error instead of an
  # unmanageable key.
  bypass_policy_lockout_safety_check = false

  tags = { Name = "${local.name_prefix}-key" }
}

resource "aws_kms_alias" "this" {
  count = var.kms_key_arn == null ? 1 : 0

  name          = "alias/${local.name_prefix}"
  target_key_id = aws_kms_key.this[0].key_id
}

# When an existing key is provided, apply the same policy this stack would
# have created on a new key. Without it the key's original policy likely
# lacks the ViaService grants RDS, ElastiCache, Secrets Manager and
# CloudWatch Logs need.
resource "aws_kms_key_policy" "existing" {
  count = var.kms_key_arn != null ? 1 : 0

  # Use the UUID, not the full ARN: the provider normalises the stored value
  # to the UUID, so passing the ARN creates a perpetual diff that re-applies
  # the policy every run — which resets KMS's eventual-consistency window and
  # makes the first resource that touches the key after the apply fail.
  key_id = regex("[a-f0-9-]+$", var.kms_key_arn)
  policy = data.aws_iam_policy_document.kms_alerting.json
}

locals {
  # Resolve to the provided key or the one this stack creates. When using an
  # existing key, flow through the key_policy resource so that every module
  # receiving this value has an implicit dependency on the policy being in
  # place — without the deferred-data-source side-effects of depends_on.
  kms_key_arn = (
    var.kms_key_arn != null
    ? aws_kms_key_policy.existing[0].id   # returns the full ARN
    : aws_kms_key.this[0].arn
  )
}

# The alerting services publish to a topic encrypted with this key, and SNS
# refuses the publish unless they can generate a data key for it. Without these
# statements the alarms and the budget appear to work and quietly deliver
# nothing, which is the worst of the available failure modes.
data "aws_iam_policy_document" "kms_alerting" {
  source_policy_documents = [data.aws_iam_policy_document.kms.json]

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
        "budgets.amazonaws.com",
        "costalerts.amazonaws.com",
        "sns.amazonaws.com",
      ]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}
