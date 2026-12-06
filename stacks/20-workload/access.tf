# ---------------------------------------------------------------------------
# Who gets in, and how
#
# This account has no IAM users and never will: the workload SCP in
# stacks/40-organization-guardrails denies creating one, or an access key. Two
# kinds of principal take their place.
#
#   Humans    arrive through IAM Identity Center, as a permission-set role.
#             The permission sets live in the management account
#             (stacks/45-identity); what lives here is the policy they attach
#             by name, and the key-policy statement (kms.tf, UseByOperators)
#             that lets them use the workload key from a laptop.
#
#   CI        arrives through GitHub's OIDC issuer, as a per-app deploy role
#             (modules/ecs-app). What lives here is the identity provider, one
#             per account, and the organization every trust policy is pinned
#             to.
#
# Nothing in this file is a credential. An OIDC provider is a public key set;
# a permission-set role can only be assumed through Identity Center; the
# developer policy grants nothing until a permission set attaches it.
# ---------------------------------------------------------------------------

locals {
  # Identity Center provisions one role per permission set into each account
  # it is assigned to, named AWSReservedSSO_<permission set>_<random suffix>
  # under the path /aws-reserved/sso.amazonaws.com/<home region>/ — and the
  # region segment is absent when Identity Center's home region is us-east-2.
  # The wildcard before AWSReservedSSO_ absorbs both spellings; the one after
  # the name absorbs the suffix, which changes if the permission set is ever
  # recreated. An organization has exactly one Identity Center, so the looser
  # path match cannot reach a second instance.
  identity_center_role_patterns = [
    for ps in var.kms_operator_permission_sets :
    "arn:aws:iam::${local.account_id}:role/aws-reserved/sso.amazonaws.com/*AWSReservedSSO_${ps}_*"
  ]

  kms_operator_arn_patterns = concat(var.kms_operator_principal_arns, local.identity_center_role_patterns)

  developer_policy_name = var.create_developer_policy ? "${local.name_prefix}-developer" : null
  ecs_arn_prefix        = "arn:aws:ecs:${var.region}:${local.account_id}"
  log_group_arn_prefix  = "arn:aws:logs:${var.region}:${local.account_id}:log-group:/aws/ecs/${local.name_prefix}"
}

# ---------------------------------------------------------------------------
# CI: GitHub's OIDC issuer as an identity provider
#
# One per account — IAM allows a single provider per issuer URL. A role trusts
# it by ARN and narrows, in its own trust policy, which repository and which
# environment may assume it; modules/ecs-app builds that role per app.
# ---------------------------------------------------------------------------

resource "aws_iam_openid_connect_provider" "github" {
  count = var.enable_github_oidc ? 1 : 0

  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]

  # IAM validates this issuer against its own trusted certificate authorities
  # and does not consult these, but the API still refuses an empty list.
  # GitHub's published values.
  thumbprint_list = [
    "6938fd4d98bab03faadb97b34396831e3780aea1",
    "1c58a3a8518e8759bf075b76b750d4f2df264fcd",
  ]

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-github-oidc" })
}

# ---------------------------------------------------------------------------
# Humans: what a developer may do in QA beyond looking
#
# Attached by name to the UrbaniQA-Developer permission set, next to the AWS
# managed ViewOnlyAccess and the bastion operator policy. Deterministic name on
# purpose: a permission set references a customer managed policy by name and
# path, in every account it is assigned to.
#
# Two grants here are decisions, not defaults, and each has a switch:
#
#   ECS Exec   a shell inside a running container, encrypted and transcribed.
#              Whoever has it can read whatever that task's role can read, so
#              this is "trusted with the QA data", not "trusted with a log".
#   Redeploy   ecs:UpdateService on this environment's services, which is the
#              deploy_command every app prints. No iam:PassRole and no
#              RegisterTaskDefinition, so a redeploy can only roll the task
#              definition Terraform registered — not swap in another.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "developer" {
  count = var.create_developer_policy ? 1 : 0

  # Read-only discovery. These take no resource-level permissions worth having.
  statement {
    sid    = "DiscoverServices"
    effect = "Allow"

    actions = [
      "ecs:ListClusters",
      "ecs:DescribeClusters",
      "ecs:ListServices",
      "ecs:DescribeServices",
      "ecs:ListTasks",
      "ecs:DescribeTasks",
      "ecs:DescribeTaskDefinition",
      "logs:DescribeLogGroups",
    ]

    resources = ["*"]
  }

  # Every log group this environment and its apps write: /aws/ecs/<prefix>/app,
  # /aws/ecs/<prefix>-<app>/app and the matching exec transcripts.
  statement {
    sid    = "ReadEnvironmentLogs"
    effect = "Allow"

    actions = [
      "logs:DescribeLogStreams",
      "logs:GetLogEvents",
      "logs:FilterLogEvents",
      "logs:StartQuery",
      "logs:StartLiveTail",
    ]

    resources = [
      "${local.log_group_arn_prefix}*",
      "${local.log_group_arn_prefix}*:*",
    ]
  }

  # Insights query results are addressed by query id, not by log group.
  statement {
    sid    = "ReadOwnLogQueries"
    effect = "Allow"

    actions = [
      "logs:GetQueryResults",
      "logs:StopQuery",
      "logs:DescribeQueries",
    ]

    resources = ["*"]
  }

  dynamic "statement" {
    for_each = var.developer_may_exec ? [1] : []

    content {
      sid     = "ExecIntoThisEnvironmentsContainers"
      effect  = "Allow"
      actions = ["ecs:ExecuteCommand"]
      resources = [
        "${local.ecs_arn_prefix}:cluster/${local.name_prefix}-*",
        "${local.ecs_arn_prefix}:task/${local.name_prefix}-*/*",
      ]
    }
  }

  # The client half of the encrypted exec channel — the same statement the
  # bastion operator policy carries for its sessions. IAM is only one of the
  # two layers: the key policy has to agree, which is what
  # kms_operator_permission_sets is for.
  dynamic "statement" {
    for_each = var.developer_may_exec ? [1] : []

    content {
      sid       = "EncryptOwnExecChannel"
      effect    = "Allow"
      actions   = ["kms:GenerateDataKey", "kms:Decrypt", "kms:DescribeKey"]
      resources = [local.kms_key_arn]
    }
  }

  dynamic "statement" {
    for_each = var.developer_may_deploy ? [1] : []

    content {
      sid       = "RedeployThisEnvironmentsServices"
      effect    = "Allow"
      actions   = ["ecs:UpdateService"]
      resources = ["${local.ecs_arn_prefix}:service/${local.name_prefix}-*/*"]
    }
  }
}

resource "aws_iam_policy" "developer" {
  count = var.create_developer_policy ? 1 : 0

  name        = local.developer_policy_name
  description = "What a developer may do in ${local.name_prefix} beyond read-only: logs, ECS Exec, redeploys. Attached by the UrbaniQA-Developer permission set."
  policy      = data.aws_iam_policy_document.developer[0].json

  tags = local.common_tags
}
