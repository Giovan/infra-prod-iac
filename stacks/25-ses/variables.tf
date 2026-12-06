variable "account_id" {
  description = "Expected account; plan fails if credentials resolve elsewhere. Null disables the guard."
  type        = string
  default     = "701179923456"
}

variable "region" {
  description = "Region for the SES identity."
  type        = string
  default     = "us-east-2"
}

variable "project" {
  description = "Project tag/prefix."
  type        = string
  default     = "urbaniqa"
}

variable "environment" {
  description = "Environment tag."
  type        = string
  default     = "qa"
}

variable "domain" {
  description = "SES domain identity."
  type        = string
  default     = "urbani.io"
}

variable "mail_from_domain" {
  description = "Custom MAIL FROM subdomain."
  type        = string
  default     = "qa-mailer.urbani.io"
}

variable "recipient_emails" {
  description = <<-EOT
    Email addresses to verify as SES RECIPIENTS so sandbox mail can reach them.
    Each triggers a confirmation email the person must click; no DNS involved.
    This is the path for urbani.com.mx teammates we have no DNS access for.

    These are recipients, not senders — the From address stays the verified
    urbani.io domain. Verifying recipients stops mattering once the account
    leaves the SES sandbox (a Support request), after which mail reaches any
    address.
  EOT
  type        = list(string)
  default = [
    "enrique.aguirre@urbani.com.mx",
    "giovanni.alfaro@urbani.com.mx",
  ]
}

variable "tags" {
  description = "Extra tags."
  type        = map(string)
  default     = {}
}
