variable "domain" {
  description = "The SES domain identity, e.g. urbani.io."
  type        = string
}

variable "mail_from_domain" {
  description = "Custom MAIL FROM subdomain, e.g. qa-mailer.urbani.io. Must be a subdomain of var.domain."
  type        = string
}

variable "region" {
  description = "Region the SES identity lives in; used to build the MAIL FROM MX target."
  type        = string
  default     = "us-east-2"
}
