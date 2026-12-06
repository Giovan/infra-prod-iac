output "app_records" {
  description = "The proxied app hostnames created and where they point."
  value       = { for k, r in cloudflare_record.app : k => "${r.name} CNAME ${r.content} (proxied=${r.proxied})" }
}

output "acm_validation_records" {
  description = "The DNS-only ACM validation records created."
  value       = { for k, r in cloudflare_record.acm_validation : k => "${r.name} CNAME ${r.content}" }
}

output "zone_id" {
  description = "Resolved Cloudflare zone id."
  value       = data.cloudflare_zone.this.id
}
