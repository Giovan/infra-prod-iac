# ---------------------------------------------------------------------------
# Route 53 failover zone
#
# A warm-standby DNS zone that mirrors the Cloudflare records. During normal
# operation it sits idle: the registrar's NS records point at Cloudflare,
# which proxies traffic and applies WAF rules. If Cloudflare goes down:
#
#   1. Change the registrar's NS records to the ones output below.
#   2. Set alb_ingress_preset = "internet" and apply, so the ALB accepts
#      traffic directly (Cloudflare IPs no longer make sense).
#   3. Once Cloudflare recovers, reverse both changes.
#
# The zone and records cost nothing beyond the $0.50/month per hosted zone
# and the per-query charges, which are negligible while the zone is not
# active. Keeping the records up to date is the price of a working failover.
#
# Each record is an alias A record pointing at the right ALB, which avoids
# the CNAME-at-apex limitation and resolves directly to the ALB IPs with no
# additional DNS lookup cost.
# ---------------------------------------------------------------------------

resource "aws_route53_zone" "failover" {
  count = var.enable_route53_failover ? 1 : 0

  name    = var.route53_failover_zone
  comment = "Warm-standby DNS for ${var.route53_failover_zone}. Activate by pointing the registrar's NS here."

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-failover-zone" })
}

locals {
  # Build the ALB lookup: each hostname resolves to the dns_name and zone_id
  # of the ALB it points at. "default" uses the platform ALB; anything else
  # must be a key in additional_albs.
  all_albs = merge(
    {
      default = {
        dns_name = module.alb.dns_name
        zone_id  = module.alb.zone_id
      }
    },
    {
      for key, alb in module.additional_albs : key => {
        dns_name = alb.dns_name
        zone_id  = alb.zone_id
      }
    },
  )

  route53_records = {
    for hostname, alb_name in var.route53_failover_records : hostname => {
      alb_dns_name = local.all_albs[alb_name].dns_name
      alb_zone_id  = local.all_albs[alb_name].zone_id
    }
  }
}

resource "aws_route53_record" "failover" {
  for_each = var.enable_route53_failover ? local.route53_records : {}

  zone_id = aws_route53_zone.failover[0].zone_id
  name    = each.key
  type    = "A"

  alias {
    name                   = each.value.alb_dns_name
    zone_id                = each.value.alb_zone_id
    evaluate_target_health = true
  }
}
