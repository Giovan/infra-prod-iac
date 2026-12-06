# ---------------------------------------------------------------------------
# Baseline guardrails
#
# SCPs set the ceiling on what any principal in a member account can do,
# including that account's own administrators. They never grant permissions,
# so an account still needs IAM policies on top of these.
#
# The management account is exempt from SCPs by design, which is also why no
# workloads should ever run in it.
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
      {
        Sid    = "ProtectSecurityTelemetry"
        Effect = "Deny"
        Action = [
          "cloudtrail:StopLogging",
          "cloudtrail:DeleteTrail",
          "cloudtrail:UpdateTrail",
          "config:DeleteConfigurationRecorder",
          "config:DeleteDeliveryChannel",
          "config:StopConfigurationRecorder",
          "guardduty:DeleteDetector",
          "guardduty:DisassociateFromMasterAccount",
          "securityhub:DisableSecurityHub",
        ]
        Resource = "*"
      },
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
        Sid    = "DenyWeakeningAccountDefaults"
        Effect = "Deny"
        Action = [
          "ec2:DisableEbsEncryptionByDefault",
          "s3:PutAccountPublicAccessBlock",
        ]
        Resource = "*"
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
}

resource "aws_organizations_policy" "baseline" {
  count = var.enable_service_control_policies ? 1 : 0

  name        = "baseline-guardrails"
  description = "Org-wide floor: no leaving, no root user, no tampering with security telemetry"
  type        = "SERVICE_CONTROL_POLICY"
  content     = local.baseline_scp

  depends_on = [aws_organizations_organization.this]
}

resource "aws_organizations_policy_attachment" "baseline" {
  count = var.enable_service_control_policies ? 1 : 0

  policy_id = aws_organizations_policy.baseline[0].id
  target_id = aws_organizations_organization.this.roots[0].id
}

resource "aws_organizations_policy" "regions" {
  count = var.enable_service_control_policies ? 1 : 0

  name        = "region-restriction"
  description = "Confine regional API calls to ${join(", ", var.allowed_regions)}"
  type        = "SERVICE_CONTROL_POLICY"
  content     = local.region_scp

  depends_on = [aws_organizations_organization.this]
}

# Attached per OU rather than at the root so the management account keeps full
# reach for org-level and billing operations.
resource "aws_organizations_policy_attachment" "regions" {
  for_each = var.enable_service_control_policies ? var.organizational_units : {}

  policy_id = aws_organizations_policy.regions[0].id
  target_id = aws_organizations_organizational_unit.this[each.key].id
}
