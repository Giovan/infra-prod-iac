# ---------------------------------------------------------------------------
# Service control policies
#
# An SCP is a ceiling, not a grant: it caps what any principal in a member
# account can do, including that account's own administrators, and it cannot
# be changed from inside the account it applies to. That last property is the
# whole reason this stack exists. Everything in stacks/15-account-security can
# be switched off by an administrator of that account; with these attached,
# switching it off is denied, and the attempt is logged by a trail the same
# administrator cannot stop.
#
# Four policies, attached at two levels:
#
#   baseline          root          every member account, security ones included
#   protect-telemetry workload OUs  not the Security OU — the audit account
#                                   administers GuardDuty and Security Hub for
#                                   everyone and needs to reconfigure them
#   regions           workload OUs
#   workload          workload OUs  no IAM users, no weakening the account
#                                   defaults the baseline stack set
#
# What is deliberately absent: denying cloudtrail:UpdateTrail and
# cloudtrail:PutEventSelectors. Those are needed to change a trail on purpose
# from inside the account; the CloudTrail-derived alarm pages on both, which
# is the right control for a legitimate change made by the wrong hands.
# ---------------------------------------------------------------------------

locals {
  # Services with no regional endpoint. Denying them by region would break IAM,
  # billing and support access everywhere.
  global_service_prefixes = [
    "iam:*",
    "organizations:*",
    "sts:*",
    "route53:*",
    "cloudfront:*",
    "support:*",
    "account:*",
    "budgets:*",
    "ce:*",
    "health:*",
    "waf:*",
    "access-analyzer:*",
  ]

  baseline_scp = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "DenyLeavingTheOrganization"
        Effect   = "Deny"
        Action   = ["organizations:LeaveOrganization"]
        Resource = "*"
      },
      {
        Sid      = "DenyRootUser"
        Effect   = "Deny"
        Action   = "*"
        Resource = "*"
        Condition = {
          StringLike = {
            "aws:PrincipalArn" = ["arn:aws:iam::*:root"]
          }
        }
      },
    ]
  })

  protect_telemetry_scp = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "DenyDisablingAuditAndDetection"
        Effect = "Deny"
        Action = [
          "cloudtrail:StopLogging",
          "cloudtrail:DeleteTrail",
          "config:DeleteConfigurationRecorder",
          "config:DeleteDeliveryChannel",
          "config:StopConfigurationRecorder",
          "config:DeleteConfigRule",
          "guardduty:DeleteDetector",
          "guardduty:DisassociateFromAdministratorAccount",
          "guardduty:DisassociateFromMasterAccount",
          "guardduty:DeleteMembers",
          "guardduty:DisassociateMembers",
          "securityhub:DisableSecurityHub",
          "securityhub:DisassociateFromAdministratorAccount",
          "securityhub:DisassociateFromMasterAccount",
          "securityhub:BatchDisableStandards",
          "access-analyzer:DeleteAnalyzer",
        ]
        Resource = "*"
      },
      {
        # The audit trail's key and the alert topic's key are tagged
        # protected=true by the baseline stack. Disabling or deleting them
        # would make every log file unreadable, which is deletion by another
        # name.
        Sid    = "DenyDestroyingProtectedKeys"
        Effect = "Deny"
        Action = [
          "kms:ScheduleKeyDeletion",
          "kms:DisableKey",
          "kms:DisableKeyRotation",
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "aws:ResourceTag/protected" = "true"
          }
        }
      },
      {
        # Deleting the log group loses the alarms' input; deleting the metric
        # filters loses the alarms. Scoped to the trail's log group by name.
        # Retention changes are not denied: setting retention is part of
        # creating the group, and a deny here would stop the baseline being
        # applied to a new account in this OU.
        Sid    = "DenyDeletingTrailLogGroup"
        Effect = "Deny"
        Action = [
          "logs:DeleteLogGroup",
          "logs:DeleteMetricFilter",
        ]
        Resource = "arn:aws:logs:*:*:log-group:/aws/cloudtrail/*"
      },
    ]
  })

  region_scp = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyUnapprovedRegions"
        Effect    = "Deny"
        NotAction = local.global_service_prefixes
        Resource  = "*"
        Condition = {
          StringNotEquals = {
            "aws:RequestedRegion" = var.allowed_regions
          }
        }
      },
    ]
  })

  workload_scp = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Sid      = "RequireImdsV2"
          Effect   = "Deny"
          Action   = "ec2:RunInstances"
          Resource = "arn:aws:ec2:*:*:instance/*"
          Condition = {
            StringNotEquals = {
              "ec2:MetadataHttpTokens" = "required"
            }
          }
        },
        {
          Sid      = "DenyUnencryptedEbs"
          Effect   = "Deny"
          Action   = ["ec2:CreateVolume"]
          Resource = "*"
          Condition = {
            Bool = {
              "ec2:Encrypted" = "false"
            }
          }
        },
        {
          # The account-level defaults stacks/15-account-security sets. From
          # inside the account they are one API call to undo; from here they
          # are not.
          #
          # Two of these actions are also how the defaults get *set*, which
          # means the baseline must be applied to an account before it is
          # moved into an OU carrying this policy. Apply first, move second;
          # docs/SECURITY.md has the order. ModifyInstanceMetadataDefaults is
          # not denied at all for that reason: it is the only way to turn the
          # IMDSv2 default on, and the RequireImdsV2 statement above already
          # stops the launch that would have needed it.
          Sid    = "DenyWeakeningAccountDefaults"
          Effect = "Deny"
          Action = [
            "ec2:DisableEbsEncryptionByDefault",
            "s3:PutAccountPublicAccessBlock",
            "iam:DeleteAccountPasswordPolicy",
          ]
          Resource = "*"
        },
        {
          # A bucket policy or ACL cannot make a bucket public while the account
          # block is on, but a bucket can still be shared with a specific
          # foreign account. This does not stop that — Access Analyzer reports
          # it — but it does stop the account-level block being lifted first.
          Sid      = "DenyDisablingBucketPublicAccessBlocks"
          Effect   = "Deny"
          Action   = ["s3:DeletePublicAccessBlock"]
          Resource = "*"
        },
      ],
      var.deny_iam_users_in_workloads ? [
        {
          Sid    = "DenyLongLivedCredentials"
          Effect = "Deny"
          Action = [
            "iam:CreateUser",
            "iam:CreateAccessKey",
            "iam:CreateLoginProfile",
            "iam:UpdateLoginProfile",
          ]
          Resource = "*"
        },
      ] : [],
    )
  })
}

resource "aws_organizations_policy" "baseline" {
  name        = "baseline-guardrails"
  description = "Every member account: cannot leave the organization, cannot act as root"
  type        = "SERVICE_CONTROL_POLICY"
  content     = local.baseline_scp
}

resource "aws_organizations_policy_attachment" "baseline_root" {
  count = var.attach_baseline_to_root ? 1 : 0

  policy_id = aws_organizations_policy.baseline.id
  target_id = data.aws_organizations_organization.this.roots[0].id
}

resource "aws_organizations_policy" "protect_telemetry" {
  name        = "protect-security-telemetry"
  description = "Workload accounts cannot switch off their own trail, detector, recorder, hub or audit key"
  type        = "SERVICE_CONTROL_POLICY"
  content     = local.protect_telemetry_scp
}

resource "aws_organizations_policy_attachment" "protect_telemetry" {
  for_each = toset(var.workload_ou_ids)

  policy_id = aws_organizations_policy.protect_telemetry.id
  target_id = each.value
}

resource "aws_organizations_policy" "regions" {
  name        = "region-restriction"
  description = "Confine regional API calls to ${join(", ", var.allowed_regions)}"
  type        = "SERVICE_CONTROL_POLICY"
  content     = local.region_scp
}

resource "aws_organizations_policy_attachment" "regions" {
  for_each = toset(var.workload_ou_ids)

  policy_id = aws_organizations_policy.regions.id
  target_id = each.value
}

resource "aws_organizations_policy" "workload" {
  name        = "workload-guardrails"
  description = "Workload accounts: IMDSv2, encrypted volumes, account defaults stay on${var.deny_iam_users_in_workloads ? ", no IAM users or access keys" : ""}"
  type        = "SERVICE_CONTROL_POLICY"
  content     = local.workload_scp
}

resource "aws_organizations_policy_attachment" "workload" {
  for_each = toset(var.workload_ou_ids)

  policy_id = aws_organizations_policy.workload.id
  target_id = each.value
}
