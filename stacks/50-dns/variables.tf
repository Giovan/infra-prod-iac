variable "cloudflare_zone" {
  description = "The Cloudflare zone (apex domain) these records live in, e.g. urbani.io."
  type        = string
}

variable "alb_dns_name" {
  description = "The shared ALB's DNS name that app hostnames CNAME to."
  type        = string
}

variable "app_hostnames" {
  description = <<-EOT
    Map of app slug -> fully qualified hostname served through the ALB.
    Each becomes a proxied CNAME to alb_dns_name. Example:
      { auth = "auth-qa.urbani.io", support = "support-qa.urbani.io" }
  EOT
  type        = map(string)
  default     = {}
}

variable "proxied" {
  description = "Whether the app CNAMEs are Cloudflare-proxied (orange cloud). Must be true when alb_ingress_preset = \"cloudflare\"."
  type        = bool
  default     = true
}

variable "acm_validation_records" {
  description = <<-EOT
    ACM DNS-validation CNAMEs to publish (grey cloud / DNS-only, as ACM requires).
    Map of arbitrary key -> { name, value }. Take these from:
      aws acm describe-certificate ... --query 'Certificate.DomainValidationOptions[].ResourceRecord'
  EOT
  type = map(object({
    name  = string
    value = string
  }))
  default = {}
}

variable "dns_ttl" {
  description = "TTL for DNS-only records (ignored for proxied records, which are always Auto)."
  type        = number
  default     = 1 # 1 = Auto in the Cloudflare provider
}
