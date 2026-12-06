# ---------------------------------------------------------------------------
# SES for UrbaniQA
#
#   1. apply: creates the domain identity, DKIM and MAIL FROM, and prints
#      cloudflare_records.
#   2. create those records in Cloudflare, DNS-only (grey cloud).
#   3. SES verifies within minutes; sending_enabled flips true.
#
# The send policy is created here and attached to an app's TASK role through
# that app's extra_task_policy_arns (see stacks/30-app/envs/auth.tfvars).
# ---------------------------------------------------------------------------

locals {
  common_tags = merge(var.tags, {
    project     = var.project
    environment = var.environment
    managed_by  = "terraform"
    stack       = "25-ses"
  })
}

module "ses" {
  source = "../../modules/ses"

  domain           = var.domain
  mail_from_domain = var.mail_from_domain
  region           = var.region
}

# Recipient verification, no DNS required.
#
# The account is in the SES sandbox, where mail can only be sent TO verified
# addresses. Verifying an email address (as opposed to a domain) is done by
# SES emailing a confirmation link that the recipient clicks — it needs no
# DNS, which is why it is the path for urbani.com.mx addresses we cannot add
# DNS for. Each entry here creates the identity and triggers that email; the
# address becomes usable as a recipient once the person clicks the link.
#
# These are NOT senders. The sender stays the verified urbani.io domain; see
# the send policy below, which is scoped to urbani.io only.
resource "aws_sesv2_email_identity" "recipient" {
  for_each = toset(var.recipient_emails)

  email_identity = each.value
  tags           = local.common_tags
}

locals {
  # The only sender identity: the verified urbani.io domain. Email-address
  # identities above are recipients, so they are deliberately absent here —
  # a compromised task still cannot send as an arbitrary address.
  sender_identity_arns = [module.ses.domain_identity_arn]
}

# Scoped send permission: ses:SendEmail / SendRawEmail from the verified
# sender identity only. Attached to app task roles that send mail. Scoping to
# this identity keeps a compromised task from sending as an arbitrary identity
# in the account.
resource "aws_iam_policy" "send_email" {
  name = "${var.project}-${var.environment}-ses-send"
  # description is ForceNew on aws_iam_policy (IAM has no update-description
  # API), and this policy is attached to live task roles, so changing it would
  # force a destroy/recreate that fails with DeleteConflict. Left as first
  # created.
  description = "Send email through the ${var.domain} SES identity."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "SendFromIdentity"
        Effect   = "Allow"
        Action   = ["ses:SendEmail", "ses:SendRawEmail"]
        Resource = local.sender_identity_arns
      },
    ]
  })

  tags = local.common_tags
}
