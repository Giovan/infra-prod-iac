# ---------------------------------------------------------------------------
# Service Connect: app-to-app calls that stay inside the VPC
#
# Without this, one app reaches another only by its public name: out through
# the NAT gateway, across Cloudflare, back in through the load balancer.
# Cloudflare sees the NAT address as a datacenter client and can answer with
# a 403 before the request ever reaches AWS, which is what payments got from
# recharges on 2026-10-08 (no trace in the ALB access logs or in recharges),
# and the NAT gateway bills every byte of the round trip.
#
# With it, every app registers in one Cloud Map namespace under its slug and
# calls another as http://<slug>. ECS adds a proxy container to each task
# that resolves that name, picks a healthy task of the target and connects to
# it directly on service_connect_port. The names are not DNS records: they
# exist only inside tasks of this namespace, which is why the namespace is the
# API-only (HTTP) kind and needs no hosted zone.
#
# The security group is a membership marker and admits nothing on its own.
# Every app that joins carries it on its tasks, and every app admits it on
# service_connect_port. That one rule per app is the whole reachability
# model: inside the mesh, any member may call any other; outside it, only the
# load balancer reaches a task, exactly as before.
#
# Service Connect and its use of Cloud Map are free. The proxy runs inside
# each task's existing CPU and memory.
# ---------------------------------------------------------------------------

resource "aws_service_discovery_http_namespace" "service_connect" {
  count = var.enable_service_connect ? 1 : 0

  name        = "${local.name_prefix}.internal"
  description = "Service Connect endpoints of the ${local.name_prefix} applications"

  tags = local.common_tags
}

resource "aws_security_group" "service_connect" {
  count = var.enable_service_connect ? 1 : 0

  name_prefix = "${local.name_prefix}-mesh-"
  description = "Service Connect members: tasks allowed to call other apps on the proxy port"
  vpc_id      = module.network.vpc_id

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-mesh" })

  lifecycle {
    create_before_destroy = true
  }
}

# Members already reach everything through their own group's egress_cidrs.
# This rule is for the app that narrows those: its calls to other apps keep
# working without it having to list the VPC range and the proxy port itself.
resource "aws_vpc_security_group_egress_rule" "service_connect" {
  count = var.enable_service_connect ? 1 : 0

  security_group_id = aws_security_group.service_connect[0].id
  description       = "Calls to the Service Connect proxies of other apps"
  cidr_ipv4         = module.network.vpc_cidr
  from_port         = var.service_connect_port
  to_port           = var.service_connect_port
  ip_protocol       = "tcp"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-mesh-egress" })
}

locals {
  # Null when off, so an app stack reads one value to decide whether to join.
  service_connect = var.enable_service_connect ? {
    namespace_arn     = aws_service_discovery_http_namespace.service_connect[0].arn
    namespace_name    = aws_service_discovery_http_namespace.service_connect[0].name
    security_group_id = aws_security_group.service_connect[0].id
    port              = var.service_connect_port
  } : null
}
