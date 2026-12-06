# ---------------------------------------------------------------------------
# SES domain identity, with Easy DKIM and a custom MAIL FROM subdomain.
#
# Like the ALB certificate, DNS lives in Cloudflare, outside this repo, so
# Terraform declares the identity and emits the exact records to create; it
# cannot complete verification by itself. Until the records exist, the identity
# stays PENDING and SES refuses to send.
#
# Records to create in Cloudflare (all DNS-only / grey cloud), from the
# cloudflare_records output:
#   - 3 DKIM CNAMEs  (<token>._domainkey.<domain> -> <token>.dkim.amazonses.com)
#   - MAIL FROM MX   (<mail_from> -> feedback-smtp.<region>.amazonses.com, prio 10)
#   - MAIL FROM SPF  (<mail_from> TXT "v=spf1 include:amazonses.com ~all")
#
# Domain verification itself is proven by the DKIM CNAMEs (SES uses DKIM-based
# verification for domains created through the v2 API), so there is no separate
# verification TXT to add.
# ---------------------------------------------------------------------------

terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.60, < 7.0"
    }
  }
}

resource "aws_ses_domain_identity" "this" {
  domain = var.domain
}

# Easy DKIM: SES generates three CNAME tokens; publishing them both proves
# domain ownership and signs outbound mail.
resource "aws_ses_domain_dkim" "this" {
  domain = aws_ses_domain_identity.this.domain
}

# Custom MAIL FROM so bounces/SPF align to a subdomain you control rather than
# amazonses.com. Requires an MX and an SPF TXT on the subdomain.
resource "aws_ses_domain_mail_from" "this" {
  domain                 = aws_ses_domain_identity.this.domain
  mail_from_domain       = var.mail_from_domain
  behavior_on_mx_failure = "UseDefaultValue"
}

locals {
  # The exact records to create in Cloudflare, DNS-only. Mirrors the ALB
  # certificate's cloudflare_records output so operators follow one pattern.
  dkim_records = [
    for t in aws_ses_domain_dkim.this.dkim_tokens : {
      type  = "CNAME"
      name  = "${t}._domainkey.${var.domain}"
      value = "${t}.dkim.amazonses.com"
      proxy = "DNS only"
    }
  ]

  mail_from_records = [
    {
      type     = "MX"
      name     = var.mail_from_domain
      value    = "feedback-smtp.${var.region}.amazonses.com"
      priority = 10
      proxy    = "DNS only"
    },
    {
      type  = "TXT"
      name  = var.mail_from_domain
      value = "v=spf1 include:amazonses.com ~all"
      proxy = "DNS only"
    },
  ]
}
