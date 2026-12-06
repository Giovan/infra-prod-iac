# ---------------------------------------------------------------------------
# One application on the shared platform
#
# The ECS half of this is not reimplemented: it calls the same ecs-service
# module the platform's own service uses, so an app created here has the same
# cluster settings, the same encrypted ECS Exec logging, the same deployment
# circuit breaker and the same autoscaling shape. What this module adds is
# everything that is specific to being one of many: a target group, a host
# rule, and reachability to shared data stores granted one app at a time.
# ---------------------------------------------------------------------------

locals {
  tags = merge(var.tags, {
    app    = var.app
    module = "ecs-app"
  })

  # Environment variables in exactly the form the platform's own service
  # receives them, so an application moved between the two needs no changes.
  db_environment = merge([
    for key, db in var.databases : {
      "${upper(replace(key, "-", "_"))}_DB_HOST" = db.address
      "${upper(replace(key, "-", "_"))}_DB_PORT" = tostring(db.port)
      "${upper(replace(key, "-", "_"))}_DB_NAME" = db.db_name
      "${upper(replace(key, "-", "_"))}_DB_USER" = db.username
    }
  ]...)

  db_secrets = merge([
    for key, db in var.databases : {
      "${upper(replace(key, "-", "_"))}_DB_PASSWORD" = "${db.secret_arn}:password::"
    }
  ]...)

  cache_environment = var.cache == null ? {} : {
    REDIS_ENDPOINT = var.cache.endpoint
    REDIS_PORT     = tostring(var.cache.port)
    REDIS_USER     = var.cache.user
    REDIS_TLS      = "true"
  }

  kafka_environment = var.kafka == null ? {} : {
    KAFKA_BOOTSTRAP_SERVERS = var.kafka.bootstrap_brokers
    KAFKA_SECURITY_PROTOCOL = "SASL_SSL"
  }

  # Caller-supplied values win, so an app can override a derived name without
  # editing this module.
  container_environment = merge(
    local.db_environment,
    local.cache_environment,
    local.kafka_environment,
    {
      APP         = var.app
      AWS_REGION  = var.region
      ENVIRONMENT = var.name
    },
    var.container_environment,
  )

  container_secrets = merge(local.db_secrets, var.container_secrets)

  # Every secret the container consumes must also be readable by the execution
  # role, or the task fails at startup with AccessDeniedException on
  # GetSecretValue. Rather than maintain that list by hand (which repeatedly
  # drifted from container_secrets and broke app startups), derive it: strip the
  # ":<jsonKey>::" suffix from each container_secrets value to get its base
  # secret ARN, and merge those in. This makes it impossible to reference a
  # secret the role cannot read.
  derived_secret_arns = distinct([
    for v in values(local.container_secrets) :
    replace(v, "/(:[^:/]*::?)?$/", "")
  ])

  readable_secret_arns = distinct(concat(
    [for db in var.databases : db.secret_arn],
    local.derived_secret_arns,
    var.extra_readable_secret_arns,
  ))

  task_policy_arns = merge(
    var.cache == null ? {} : { cache = var.cache.client_policy_arn },
    var.kafka == null ? {} : { kafka = var.kafka.client_policy_arn },
    var.extra_task_policy_arns,
  )

  # AWS caps a target group name at 32 characters. Rather than truncate — which
  # can strand two long app names on the same string, or leave a trailing
  # hyphen the API rejects — the precondition below refuses the plan and says
  # what to shorten.
  #
  # The port is part of the name whenever it is not the variable's default. A
  # target group's port cannot be changed, so a new port means a new target
  # group, and because the resource is create_before_destroy the replacement is
  # created while the old one still exists. With a fixed name that apply fails
  # with "Target Group already exists" and leaves the stack half-applied (seen
  # 2026-10-01 moving coupons from 8080 to 3000). Apps on the default port keep
  # the shorter original name so adopting this rule did not replace every
  # target group already deployed.
  tg_name = var.container_port == 8080 ? "${var.name}-tg" : "${var.name}-${var.container_port}-tg"

  alarm_actions = var.alert_topic_arn == null ? [] : [var.alert_topic_arn]

  # The container-level probe, built from the preset so a tfvars line stays
  # one line. Exec form throughout: the Node images ship no shell, and a
  # CMD-SHELL check there fails every deployment with no useful message.
  probe_url = "http://127.0.0.1:${var.container_port}${coalesce(try(var.container_health_check.path, null), var.health_check_path)}"
  probe_commands = {
    node = ["CMD", "node", "-e", "require('http').get('${local.probe_url}', r => process.exit(r.statusCode < 400 ? 0 : 1)).on('error', () => process.exit(1))"]
    wget = ["CMD", "wget", "-q", "-O", "/dev/null", local.probe_url]
    curl = ["CMD", "curl", "-fsS", "-o", "/dev/null", local.probe_url]
  }
  container_health_check = var.container_health_check == null ? null : {
    command      = coalesce(var.container_health_check.command, lookup(local.probe_commands, coalesce(var.container_health_check.runtime, "node"), null))
    interval     = var.container_health_check.interval
    timeout      = var.container_health_check.timeout
    retries      = var.container_health_check.retries
    start_period = var.container_health_check.start_period
  }
}

# ---------------------------------------------------------------------------
# Routing
#
# The target group and the rule live here; the load balancer and its security
# group belong to the shared stack and are only referenced. That split is what
# lets an app be destroyed without any chance of taking the ALB with it.
# ---------------------------------------------------------------------------

resource "aws_lb_target_group" "this" {
  name        = local.tg_name
  port        = var.container_port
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

    precondition {
      condition     = length(local.tg_name) <= 32
      error_message = "Target group name \"${local.tg_name}\" is ${length(local.tg_name)} characters and AWS allows 32. Shorten the app slug by ${length(local.tg_name) - 32}: it is appended to the platform prefix \"${trimsuffix(var.name, "-${var.app}")}\"."
    }
  }
}

resource "aws_lb_listener_rule" "this" {
  listener_arn = var.alb_listener_arn
  priority     = var.listener_rule_priority

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this.arn
  }

  condition {
    host_header {
      values = var.host_headers
    }
  }

  # A second condition is ANDed with the first, so this narrows the host rather
  # than widening it. Absent when no patterns are given.
  dynamic "condition" {
    for_each = length(var.path_patterns) > 0 ? [1] : []

    content {
      path_pattern {
        values = var.path_patterns
      }
    }
  }

  tags = merge(local.tags, { Name = "${var.name}-rule" })
}

# ---------------------------------------------------------------------------
# Cluster, service, roles and autoscaling
# ---------------------------------------------------------------------------

module "service" {
  source = "../ecs-service"

  name   = var.name
  region = var.region

  vpc_id     = var.vpc_id
  subnet_ids = var.subnet_ids

  target_group_arn      = aws_lb_target_group.this.arn
  alb_security_group_id = var.alb_security_group_id

  container_image = var.container_image
  container_name  = var.app
  container_port  = var.container_port

  container_environment = local.container_environment
  container_secrets     = local.container_secrets
  readable_secret_arns  = local.readable_secret_arns

  additional_task_policy_arns = local.task_policy_arns
  task_readable_secret_arns   = var.task_readable_secret_arns
  scoped_ecr_repository_arns  = var.ecr_repository_arns

  readonly_root_filesystem = var.readonly_root_filesystem
  writable_volumes         = var.writable_volumes
  container_user           = var.container_user
  chown_writable_volumes   = var.chown_writable_volumes
  drop_linux_capabilities  = var.drop_linux_capabilities
  egress_cidrs             = var.egress_cidrs

  desired_count = var.desired_count
  min_count     = var.min_count
  max_count     = var.max_count
  task_cpu      = var.task_cpu
  task_memory   = var.task_memory

  compute_mode             = var.compute_mode
  cpu_architecture         = var.cpu_architecture
  fargate_on_demand_base   = var.fargate_on_demand_base
  fargate_on_demand_weight = var.fargate_on_demand_weight
  fargate_spot_weight      = var.fargate_spot_weight

  health_check_grace_period_seconds = var.health_check_grace_period_seconds
  container_health_check            = local.container_health_check

  kms_key_arn        = var.kms_key_arn
  log_retention_days = var.log_retention_days
  container_insights = var.container_insights
  action_logs        = var.action_logs

  # The slug is the name other apps dial, so it is unique in the namespace for
  # the same reason it is unique on the load balancer. Spelled out rather than
  # merge()d: Terraform types a conditional's null after its other branch, and
  # a merge() of a null input has only discovery_name, which the module's
  # variable then refuses even though the value is null.
  service_connect = var.service_connect == null ? null : {
    namespace_arn               = var.service_connect.namespace_arn
    security_group_id           = var.service_connect.security_group_id
    ingress_port                = var.service_connect.ingress_port
    per_request_timeout_seconds = var.service_connect.per_request_timeout_seconds
    discovery_name              = var.app
  }

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Reachability to the shared data tier
#
# One rule per app per store, each naming the app in its description. The
# platform's own rules live in stacks/20-workload/data-access.tf; these are the
# per-app additions, and `make data-access` lists both together so the full
# picture is still one command away even though it is no longer one file.
#
# Each rule references this app's own security group, so two apps never
# produce the same rule and never collide on a duplicate.
# ---------------------------------------------------------------------------

# Keyed by port rather than by database, because every Postgres instance the
# platform builds shares one security group and one listener port: attaching
# to two databases is still a single rule, and asking for the same rule twice
# is a duplicate AWS refuses.
resource "aws_vpc_security_group_ingress_rule" "postgres" {
  for_each = toset([for db in var.databases : tostring(db.port)])

  security_group_id            = var.database_security_group_id
  description                  = "Postgres from ${var.app}"
  referenced_security_group_id = module.service.security_group_id
  from_port                    = tonumber(each.value)
  to_port                      = tonumber(each.value)
  ip_protocol                  = "tcp"

  tags = merge(local.tags, { Name = "${var.name}-db-from-${var.app}" })

  lifecycle {
    precondition {
      condition     = var.database_security_group_id != null
      error_message = "database_security_group_id must be set when databases is non-empty: the rule has no security group to attach to."
    }
  }
}

resource "aws_vpc_security_group_ingress_rule" "cache" {
  count = var.cache != null ? 1 : 0

  security_group_id            = var.cache.security_group_id
  description                  = "Valkey from ${var.app}"
  referenced_security_group_id = module.service.security_group_id
  from_port                    = var.cache.port
  to_port                      = var.cache.port
  ip_protocol                  = "tcp"

  tags = merge(local.tags, { Name = "${var.name}-cache-from-${var.app}" })
}

resource "aws_vpc_security_group_ingress_rule" "kafka" {
  count = var.kafka != null ? 1 : 0

  security_group_id            = var.kafka.security_group_id
  description                  = "Kafka SASL/IAM from ${var.app}"
  referenced_security_group_id = module.service.security_group_id
  from_port                    = var.kafka.port
  to_port                      = var.kafka.port
  ip_protocol                  = "tcp"

  tags = merge(local.tags, { Name = "${var.name}-kafka-from-${var.app}" })
}
