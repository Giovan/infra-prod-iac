output "domain_identity_arn" {
  description = "ARN of the SES domain identity, for scoping ses:SendEmail."
  value       = aws_ses_domain_identity.this.arn
}

output "domain" {
  description = "The verified domain."
  value       = aws_ses_domain_identity.this.domain
}

output "mail_from_domain" {
  description = "The custom MAIL FROM subdomain."
  value       = aws_ses_domain_mail_from.this.mail_from_domain
}

output "dkim_tokens" {
  description = "The three Easy DKIM tokens."
  value       = aws_ses_domain_dkim.this.dkim_tokens
}

# Every DNS record to create in Cloudflare, DNS-only (grey cloud). Mirrors the
# ALB certificate's cloudflare_records output.
output "cloudflare_records" {
  description = "DNS records to create in Cloudflare for SES: 3 DKIM CNAMEs, MAIL FROM MX and SPF TXT."
  value = {
    dkim      = local.dkim_records
    mail_from = local.mail_from_records
    all       = concat(local.dkim_records, local.mail_from_records)
  }
}
