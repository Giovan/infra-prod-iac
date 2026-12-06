output "cloudflare_records" {
  description = "DNS records to create in Cloudflare (DNS-only): 3 DKIM CNAMEs, MAIL FROM MX and SPF TXT."
  value       = module.ses.cloudflare_records
}

output "recipient_emails" {
  description = "Addresses verified (or pending verification) as SES recipients. Each must click the confirmation email SES sends before sandbox mail reaches it."
  value       = [for id in aws_sesv2_email_identity.recipient : id.email_identity]
}

output "domain_identity_arn" {
  description = "Primary SES domain identity ARN."
  value       = module.ses.domain_identity_arn
}

output "sender_identity_arns" {
  description = "SES identities the send policy authorizes: the urbani.io domain only. Recipients are separate and cannot send."
  value       = local.sender_identity_arns
}

output "send_policy_arn" {
  description = "Attach this to an app's task role via extra_task_policy_arns to let it send email."
  value       = aws_iam_policy.send_email.arn
}

output "from_address_hint" {
  description = "Any address at the verified domain is a valid sender once verification completes."
  value       = "no-reply@${var.domain}"
}
