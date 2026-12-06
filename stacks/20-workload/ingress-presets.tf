# ---------------------------------------------------------------------------
# Who may reach the load balancer
#
# Three presets.
#
#   internet    Anyone. The default, and correct until a hostname is proxied.
#   cloudflare  Cloudflare's published IPv4 ranges only. For a hostname behind
#               Cloudflare (orange cloud): the load balancer answers Cloudflare
#               and nobody else, so the WAF and DDoS protection at the edge
#               cannot be walked around by resolving the ALB's own name and
#               connecting to it directly — which is the first thing anyone
#               probing the domain tries.
#   custom      Whatever alb_ingress_cidrs says.
#
# The Cloudflare list is fixed here rather than fetched at plan time, so a plan
# never depends on reaching Cloudflare's API and never changes under you. The
# ranges have been stable for years and changes are announced in advance;
# `make cloudflare-ranges-check` diffs this list against the published one.
# ---------------------------------------------------------------------------

locals {
  # https://www.cloudflare.com/ips-v4 — checked 2026-09-11. IPv4 only: the load
  # balancer is IPv4, and Cloudflare reaches an IPv4-only origin over IPv4.
  cloudflare_ipv4_ranges = [
    "173.245.48.0/20",
    "103.21.244.0/22",
    "103.22.200.0/22",
    "103.31.4.0/22",
    "141.101.64.0/18",
    "108.162.192.0/18",
    "190.93.240.0/20",
    "188.114.96.0/20",
    "197.234.240.0/22",
    "198.41.128.0/17",
    "162.158.0.0/15",
    "104.16.0.0/13",
    "104.24.0.0/14",
    "172.64.0.0/13",
    "131.0.72.0/22",
  ]

  alb_ingress_presets = {
    internet   = ["0.0.0.0/0"]
    cloudflare = local.cloudflare_ipv4_ranges
    custom     = var.alb_ingress_cidrs
  }

  alb_ingress_cidrs = local.alb_ingress_presets[var.alb_ingress_preset]
}
