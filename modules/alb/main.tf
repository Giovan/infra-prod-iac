locals {
  tags     = merge(var.tags, { module = "alb" })
  https    = var.enable_https != null ? var.enable_https : var.certificate_arn != null
  lb_name  = substr("${var.name}-alb", 0, 32)
  tg_name  = substr("${var.name}-tg", 0, 32)
  sg_ports = local.https ? [80, 443] : [80]

  # Ports the load balancer may forward to: its own service, plus anything an
  # app stack attaches through a listener rule.
  target_ports = toset([for p in concat([var.target_port], var.additional_target_ports) : tostring(p)])
  log_count    = var.access_logs_bucket != null ? 1 : 0
}

resource "aws_security_group" "this" {
  name_prefix = "${var.name}-alb-"
  description = "Load balancer ingress from clients, egress to the ECS tasks only"
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-alb" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "listener" {
  for_each = {
    for pair in setproduct(local.sg_ports, var.ingress_cidrs) :
    "${pair[0]}-${pair[1]}" => { port = pair[0], cidr = pair[1] }
  }

  security_group_id = aws_security_group.this.id
  description       = "Client traffic on ${each.value.port}"
  cidr_ipv4         = each.value.cidr
  from_port         = each.value.port
  to_port           = each.value.port
  ip_protocol       = "tcp"
}

# Egress is deliberately expressed as a CIDR rather than the ECS security group:
# a security-group reference in both directions would make the two modules
# depend on each other and Terraform would refuse to build the graph.
resource "aws_vpc_security_group_egress_rule" "to_targets" {
  for_each = local.target_ports

  security_group_id = aws_security_group.this.id
  description       = "Forward to ECS tasks inside the VPC on ${each.value}"
  cidr_ipv4         = var.vpc_cidr
  from_port         = tonumber(each.value)
  to_port           = tonumber(each.value)
  ip_protocol       = "tcp"
}

resource "aws_lb" "this" {
  name               = local.lb_name
  internal           = var.internal
  load_balancer_type = "application"
  subnets            = var.subnet_ids
  security_groups    = [aws_security_group.this.id]

  idle_timeout               = var.idle_timeout
  enable_http2               = true
  drop_invalid_header_fields = true
  enable_deletion_protection = var.enable_deletion_protection

  dynamic "access_logs" {
    for_each = range(local.log_count)

    content {
      bucket  = var.access_logs_bucket
      prefix  = var.name
      enabled = true
    }
  }

  tags = merge(local.tags, { Name = local.lb_name })
}

# target_type = "ip" is required for Fargate: every task gets its own ENI
# address in the app subnets and registers itself as a target.
resource "aws_lb_target_group" "this" {
  name        = local.tg_name
  port        = var.target_port
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  deregistration_delay = var.deregistration_delay

  health_check {
    enabled             = true
    path                = var.health_check_path
    matcher             = var.health_check_matcher
    protocol            = "HTTP"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = merge(local.tags, { Name = local.tg_name })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  dynamic "default_action" {
    for_each = local.https ? [1] : []

    content {
      type = "redirect"

      redirect {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }
  }

  dynamic "default_action" {
    for_each = local.https ? [] : [1]

    content {
      type             = "forward"
      target_group_arn = aws_lb_target_group.this.arn
    }
  }

  tags = local.tags
}

resource "aws_lb_listener" "https" {
  count = local.https ? 1 : 0

  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = var.ssl_policy
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this.arn
  }

  tags = local.tags

  lifecycle {
    # Checked at apply when the ARN is not known earlier.
    precondition {
      condition     = var.certificate_arn != null
      error_message = "enable_https is true but certificate_arn is null: there is no certificate to terminate TLS with."
    }
  }
}
