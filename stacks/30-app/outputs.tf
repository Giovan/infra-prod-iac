output "app" {
  description = "What was built, and where it answers."
  value = {
    name    = local.name_prefix
    cluster = module.app.cluster_name
    service = module.app.service_name
    # The module renders https:// unconditionally; until the platform has a
    # validated certificate the load balancer only answers on port 80, so the
    # scheme here follows what is actually listening.
    urls = [for h in var.host_headers : "${local.platform_https ? "https" : "http"}://${h}"]
    # What other apps put in their *_URL settings to call this one inside the
    # VPC. Null until the app has joined Service Connect.
    internal_url = module.app.internal_url
    target_group = module.app.target_group_arn
    log_group    = module.app.log_group_name
  }
}

output "commands" {
  description = "Copy-paste operations for this app."
  value = {
    deploy = module.app.deploy_command
    logs   = module.app.logs_command
    exec   = module.app.exec_command

    # Before DNS exists the listener rule still matches the Host header, so
    # the load balancer can be hit by name with the header set by hand. Once
    # the platform answers only Cloudflare, that path is closed on purpose and
    # the test has to go through the real hostname.
    smoke_test = (
      local.ingress_preset == "cloudflare"
      ? "curl -sSI https://${var.host_headers[0]}${var.health_check_path}"
      : "curl -sSI -H 'Host: ${var.host_headers[0]}' ${local.platform_https ? "https" : "http"}://${local.selected_alb.dns_name}${var.health_check_path}${local.platform_https ? " --insecure   # the ALB's certificate is for your hostname, not its own" : ""}"
    )
  }
}

# ---------------------------------------------------------------------------
# Cloudflare
# ---------------------------------------------------------------------------

locals {
  # try(): a platform applied before these outputs existed still works, and
  # reads as an internet-facing, HTTP-only load balancer until it is re-applied.
  ingress_preset = try(local.selected_alb.ingress_preset, "internet")
  platform_https = try(local.selected_alb.https, local.selected_alb.https_listener_arn != null)
}

output "cloudflare_records" {
  description = <<-EOT
    The DNS record for each of this app's hostnames, ready to paste. CNAME to
    the shared load balancer; proxied (orange cloud) with SSL/TLS mode Full
    (strict) once the platform has a certificate.
  EOT
  value = {
    for h in var.host_headers : h => {
      type   = "CNAME"
      name   = h
      target = local.selected_alb.dns_name

      proxy = (
        local.ingress_preset == "cloudflare"
        ? "Proxied (orange cloud) — required: the load balancer answers only Cloudflare"
        : (local.platform_https
          ? "Proxied (orange cloud), SSL/TLS mode Full (strict); or DNS only to bypass Cloudflare"
        : "DNS only (grey cloud) until the platform has a certificate; Cloudflare will not proxy to an HTTP-only origin in Full (strict)")
      )

      paste = "${h}  CNAME  ${local.selected_alb.dns_name}"
    }
  }
}

# ---------------------------------------------------------------------------
# GitHub Actions
# ---------------------------------------------------------------------------

output "github" {
  description = <<-EOT
    Null until github_repository is set. Then: the deploy role, the token
    subjects it trusts, a complete workflow to commit to the repository, and —
    when the platform pins the organization id — the one-line command that
    makes GitHub put that id in the token. Nothing here is a secret.
  EOT
  value       = module.app.github
}

output "identity" {
  description = "Roles and the security group, for granting this app anything the template does not cover."
  value = {
    task_role_arn      = module.app.task_role_arn
    execution_role_arn = module.app.execution_role_arn
    security_group_id  = module.app.security_group_id
  }
}

output "alarm_names" {
  description = "Alarms watching this app."
  value       = module.app.alarm_names
}
