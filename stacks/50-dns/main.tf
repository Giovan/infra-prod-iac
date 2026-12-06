# Look up the zone id from its name, so the token only needs zone-scoped access
# and the id never has to live in tfvars.
data "cloudflare_zone" "this" {
  name = var.cloudflare_zone
}

# One proxied CNAME per app hostname -> the shared ALB.
#
# proxied = true is required once the ALB is locked to Cloudflare ranges
# (alb_ingress_preset = "cloudflare"); a grey-cloud record would be refused by
# the ALB security group. The value is the record NAME ONLY relative behaviour
# is avoided by passing the full hostname, which the provider accepts.
resource "cloudflare_record" "app" {
  for_each = var.app_hostnames

  zone_id = data.cloudflare_zone.this.id
  name    = each.value # full hostname, e.g. "info-qa.urbani.io" — provider stores it correctly, no zone doubling
  type    = "CNAME"
  content = var.alb_dns_name
  proxied = var.proxied
  ttl     = 1 # must be 1 (Auto) when proxied; Cloudflare rejects other TTLs for proxied records

  comment = "Managed by stacks/50-dns. App '${each.key}' -> shared ALB."
}

# ACM DNS-validation records. These MUST be DNS-only (grey cloud): a proxied
# validation record answers with Cloudflare addresses and never validates.
resource "cloudflare_record" "acm_validation" {
  for_each = var.acm_validation_records

  zone_id = data.cloudflare_zone.this.id
  name    = each.value.name
  type    = "CNAME"
  content = each.value.value
  proxied = false
  ttl     = var.dns_ttl

  comment = "Managed by stacks/50-dns. ACM validation '${each.key}'."
}
