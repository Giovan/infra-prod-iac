locals {
  tags = merge(var.tags, { module = "ecs-service" })

  ec2 = var.compute_mode == "ec2"

  scope_ecr = length(var.scoped_ecr_repository_arns) > 0

  # On EC2 there is one capacity provider and everything lands on it. On Fargate
  # a base of on-demand tasks is placed first, then the remainder is split
  # between on-demand and Spot by weight. Zero-weight entries are dropped so the
  # service does not carry a provider it never uses.
  capacity_strategy = local.ec2 ? [
    {
      capacity_provider = aws_ecs_capacity_provider.ec2[0].name
      weight            = 1
      base              = 0
    }
    ] : [
    for entry in [
      {
        capacity_provider = "FARGATE"
        weight            = var.fargate_on_demand_weight
        base              = var.fargate_on_demand_base
      },
      {
        capacity_provider = "FARGATE_SPOT"
        weight            = var.fargate_spot_weight
        base              = 0
      },
    ] : entry if entry.weight > 0 || entry.base > 0
  ]

  cluster_capacity_providers = local.ec2 ? [aws_ecs_capacity_provider.ec2[0].name] : ["FARGATE", "FARGATE_SPOT"]

  # The port mapping's name is how Service Connect finds the port to serve.
  port_name       = "http"
  service_connect = var.service_connect != null

  # Fargate creates each scratch volume owned by root with mode 755, so a
  # container_user other than root gets EACCES on its first write. When asked,
  # a second container runs first as root, chowns every writable volume to
  # container_user and exits; the app container waits for that to succeed. It
  # runs the app's own image, so nothing new has to be pulled or authorised.
  chown_volumes = var.chown_writable_volumes && length(var.writable_volumes) > 0

  volume_mount_points = [
    for name, path in var.writable_volumes : {
      sourceVolume  = name
      containerPath = path
      readOnly      = false
    }
  ]

  # Terraform evaluates this local even when chown_volumes is false and the
  # container is never emitted, so it must not interpolate a null: a service
  # that leaves container_user unset (the platform's own, for one) would fail
  # to plan. The coalesce is only ever reached in that unused case; the
  # precondition below insists on a real uid whenever the container is used.
  volume_init_container = {
    name       = "volume-init"
    image      = var.container_image
    essential  = false
    user       = "0"
    entryPoint = ["/bin/sh", "-c"]
    command    = ["chown ${coalesce(var.container_user, "0")} ${join(" ", [for p in values(var.writable_volumes) : "'${p}'"])}"]

    readonlyRootFilesystem = true
    mountPoints            = local.volume_mount_points

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.app.name
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = "volume-init"
      }
    }
  }

  # Null-valued keys are dropped from the JSON entirely, so an unset hardening
  # option leaves the field absent rather than sending an explicit null that
  # the ECS API would reject.
  container_definitions = concat(local.chown_volumes ? [local.volume_init_container] : [], [
    {
      name      = var.container_name
      image     = var.container_image
      essential = true

      dependsOn = local.chown_volumes ? [{ containerName = "volume-init", condition = "SUCCESS" }] : null

      # appProtocol makes the Service Connect proxy speak HTTP rather than
      # pass bytes through: requests are balanced one by one across the
      # target's tasks instead of per kept-alive connection, a timeout applies
      # per request, and ECS publishes request counts, 4xx/5xx and response
      # time per app. Absent without Service Connect, where nothing reads it.
      portMappings = [{
        name          = local.port_name
        containerPort = var.container_port
        hostPort      = var.container_port
        protocol      = "tcp"
        appProtocol   = local.service_connect ? "http" : null
      }]

      environment = [for k, v in var.container_environment : { name = k, value = v }]
      secrets     = [for k, v in var.container_secrets : { name = k, valueFrom = v }]

      # Run by the ECS agent inside the container. A container that is up but
      # not answering is stopped and replaced on this check alone, without
      # waiting for the load balancer's three failures, and the task shows as
      # UNHEALTHY with the command's output in describe-tasks, which is more
      # than "Task failed ELB health checks" ever says. Absent when unset.
      healthCheck = var.container_health_check == null ? null : {
        command     = var.container_health_check.command
        interval    = var.container_health_check.interval
        timeout     = var.container_health_check.timeout
        retries     = var.container_health_check.retries
        startPeriod = var.container_health_check.start_period
      }

      user                   = var.container_user
      readonlyRootFilesystem = var.readonly_root_filesystem

      mountPoints = local.volume_mount_points

      # Required for ECS Exec to attach a shell to a running task.
      linuxParameters = {
        initProcessEnabled = true

        capabilities = length(var.drop_linux_capabilities) > 0 ? {
          drop = var.drop_linux_capabilities
        } : null
      }

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.app.name
          "awslogs-region"        = var.region
          "awslogs-stream-prefix" = "ecs"
        }
      }
    }
  ])
}

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "app" {
  name              = "/aws/ecs/${var.name}/app"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = local.tags
}

# Action Logs: what the scheduler did and why, per deployment. The service
# events on the cluster keep the last hundred lines; this keeps all of them
# for log_retention_days, with the reason a task was stopped next to the
# decision that stopped it. Vended logs are written by delivery.logs.amazonaws.com
# under the account's resource policy (stacks/20-workload), which is why the
# group is not KMS-encrypted: that would also need the key policy to admit
# the delivery service, for data that holds no application content.
resource "aws_cloudwatch_log_group" "action_logs" {
  count = var.action_logs.enabled ? 1 : 0

  name              = "/aws/vendedlogs/ecs/action-logs/${var.name}-cluster"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_cloudwatch_log_delivery_source" "action_logs" {
  count = var.action_logs.enabled ? 1 : 0

  name         = "${var.name}-ecs-action-logs"
  log_type     = "ACTION_LOGS"
  resource_arn = aws_ecs_cluster.this.arn

  # The policy name is only recorded, but referencing it orders this after
  # the policy when both are created in the same apply.
  tags = merge(local.tags, var.action_logs.resource_policy_name == null ? {} : {
    resource_policy = var.action_logs.resource_policy_name
  })
}

resource "aws_cloudwatch_log_delivery_destination" "action_logs" {
  count = var.action_logs.enabled ? 1 : 0

  name          = "${var.name}-ecs-action-logs"
  output_format = "json"

  delivery_destination_configuration {
    destination_resource_arn = aws_cloudwatch_log_group.action_logs[0].arn
  }

  tags = local.tags
}

resource "aws_cloudwatch_log_delivery" "action_logs" {
  count = var.action_logs.enabled ? 1 : 0

  delivery_source_name     = aws_cloudwatch_log_delivery_source.action_logs[0].name
  delivery_destination_arn = aws_cloudwatch_log_delivery_destination.action_logs[0].arn

  tags = local.tags
}

resource "aws_cloudwatch_log_group" "exec" {
  name              = "/aws/ecs/${var.name}/exec"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = local.tags
}

# The Service Connect proxy's own output, apart from the app's so that
# `aws logs tail .../app` stays the application and nothing else, and so the
# observability collector, which reads only groups ending in /app, does not
# take a proxy warning for an application error.
resource "aws_cloudwatch_log_group" "service_connect" {
  count = local.service_connect ? 1 : 0

  name              = "/aws/ecs/${var.name}/service-connect"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Cluster
# ---------------------------------------------------------------------------

resource "aws_ecs_cluster" "this" {
  name = "${var.name}-cluster"

  setting {
    name  = "containerInsights"
    value = var.container_insights ? "enabled" : "disabled"
  }

  # Every `aws ecs execute-command` session is encrypted and audited.
  configuration {
    execute_command_configuration {
      kms_key_id = var.kms_key_arn
      logging    = "OVERRIDE"

      log_configuration {
        cloud_watch_encryption_enabled = var.kms_key_arn != null
        cloud_watch_log_group_name     = aws_cloudwatch_log_group.exec.name
      }
    }
  }

  tags = local.tags
}

resource "aws_ecs_cluster_capacity_providers" "this" {
  cluster_name       = aws_ecs_cluster.this.name
  capacity_providers = local.cluster_capacity_providers

  dynamic "default_capacity_provider_strategy" {
    for_each = local.capacity_strategy

    content {
      capacity_provider = default_capacity_provider_strategy.value.capacity_provider
      weight            = default_capacity_provider_strategy.value.weight
      base              = default_capacity_provider_strategy.value.base
    }
  }
}

# ---------------------------------------------------------------------------
# Networking
# ---------------------------------------------------------------------------

resource "aws_security_group" "service" {
  name_prefix = "${var.name}-svc-"
  description = "ECS tasks: ingress from the load balancer only"
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-svc" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "from_alb" {
  security_group_id            = aws_security_group.service.id
  description                  = "Application traffic from the load balancer"
  referenced_security_group_id = var.alb_security_group_id
  from_port                    = var.container_port
  to_port                      = var.container_port
  ip_protocol                  = "tcp"
}

# Other members of the Service Connect namespace, on the proxy port only. The
# container port stays the load balancer's alone, so nothing in the VPC can
# reach the app without going through the proxy and its timeout.
resource "aws_vpc_security_group_ingress_rule" "from_service_connect" {
  count = local.service_connect ? 1 : 0

  security_group_id            = aws_security_group.service.id
  description                  = "Calls from other apps through Service Connect"
  referenced_security_group_id = var.service_connect.security_group_id
  from_port                    = var.service_connect.ingress_port
  to_port                      = var.service_connect.ingress_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "outbound" {
  for_each = toset(var.egress_cidrs)

  security_group_id = aws_security_group.service.id
  description       = "Outbound to ${each.value}"
  cidr_ipv4         = each.value
  ip_protocol       = "-1"
}

# ---------------------------------------------------------------------------
# IAM
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "execution" {
  name_prefix        = "${substr(var.name, 0, 22)}-exec-"
  description        = "Pulls images, writes logs and resolves secrets when a task starts"
  assume_role_policy = data.aws_iam_policy_document.assume.json

  tags = local.tags
}

# The managed policy grants image pull on every repository in the account. It
# stays the default because it is what makes the module work out of the box,
# but any service that names its repositories gets the scoped equivalent below
# instead of, not in addition to, this one.
resource "aws_iam_role_policy_attachment" "execution_managed" {
  count = local.scope_ecr ? 0 : 1

  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "execution_scoped" {
  count = local.scope_ecr ? 1 : 0

  # Takes no resource and cannot be scoped. It only returns a token; what that
  # token may then fetch is decided by the statement below.
  statement {
    sid       = "AuthenticateToRegistry"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid    = "PullNamedRepositoriesOnly"
    effect = "Allow"

    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchGetImage",
    ]

    resources = var.scoped_ecr_repository_arns
  }

  # GuardDuty Runtime Monitoring adds its agent as an extra container in every
  # Fargate task, pulled from an AWS-owned account. That container is
  # essential, so without this the task never starts: the pull returns 403 and
  # the whole task is stopped with CannotPullContainerError, before the
  # application container runs at all. Scoping image pull to this app's own
  # repositories is exactly what causes it, so the two have to be granted
  # together.
  #
  # The repository name is fixed and published by AWS; only the account id
  # differs per region, which is why that segment is a wildcard rather than a
  # literal. It grants nothing beyond pulling that one agent image.
  statement {
    sid    = "PullGuardDutyRuntimeAgent"
    effect = "Allow"

    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchGetImage",
    ]

    resources = ["arn:aws:ecr:${var.region}:*:repository/aws-guardduty-agent-fargate"]
  }

  statement {
    sid    = "WriteOwnLogsOnly"
    effect = "Allow"

    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
    ]

    resources = concat(
      [
        "${aws_cloudwatch_log_group.app.arn}:*",
        "${aws_cloudwatch_log_group.exec.arn}:*",
      ],
      [for g in aws_cloudwatch_log_group.service_connect : "${g.arn}:*"],
    )
  }
}

resource "aws_iam_role_policy" "execution_scoped" {
  count = local.scope_ecr ? 1 : 0

  name   = "pull-and-log"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution_scoped[0].json
}

data "aws_iam_policy_document" "execution_secrets" {
  count = length(var.readable_secret_arns) > 0 ? 1 : 0

  statement {
    sid       = "ReadInjectedSecrets"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = var.readable_secret_arns
  }

  dynamic "statement" {
    for_each = var.kms_key_arn != null ? [var.kms_key_arn] : []

    content {
      sid       = "DecryptSecrets"
      effect    = "Allow"
      actions   = ["kms:Decrypt"]
      resources = [statement.value]
    }
  }
}

resource "aws_iam_role_policy" "execution_secrets" {
  count = length(var.readable_secret_arns) > 0 ? 1 : 0

  name   = "read-secrets"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution_secrets[0].json
}

resource "aws_iam_role" "task" {
  name_prefix        = "${substr(var.name, 0, 22)}-task-"
  description        = "Identity the application code runs as"
  assume_role_policy = data.aws_iam_policy_document.assume.json

  tags = local.tags
}

# ECS Exec talks to SSM message channels from inside the task.
data "aws_iam_policy_document" "task_exec_command" {
  statement {
    sid    = "SsmMessageChannels"
    effect = "Allow"
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "ExecSessionLogging"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:DescribeLogStreams",
      "logs:PutLogEvents",
    ]
    resources = ["${aws_cloudwatch_log_group.exec.arn}:*"]
  }

  dynamic "statement" {
    for_each = var.kms_key_arn != null ? [var.kms_key_arn] : []

    content {
      sid       = "ExecSessionEncryption"
      effect    = "Allow"
      actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
      resources = [statement.value]
    }
  }
}

resource "aws_iam_role_policy" "task_exec_command" {
  name   = "ecs-exec"
  role   = aws_iam_role.task.id
  policy = data.aws_iam_policy_document.task_exec_command.json
}

# Client access to the cache and the Kafka cluster arrives here, so the data
# stores keep ownership of the policies that describe their own resources.
# Keyed by label, because the ARNs are created by this same apply.
# ---------------------------------------------------------------------------
# Secrets the application fetches for itself, at runtime
#
# Distinct from container_secrets, which the *execution* role resolves once and
# injects before the process starts. This grant is for an application that
# calls GetSecretValue itself with its own task role — so the permission has to
# live on the task role, and it lasts for the life of the task rather than the
# instant before it.
#
# Patterns rather than exact ARNs on purpose: a Secrets Manager ARN ends in a
# random six-character suffix, so "secret:qa/UrbaniApp/*" is how a whole group
# is named, and a group added later needs no change here. Keep the prefixes
# narrow — everything matching is readable for as long as the task runs.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "task_secrets" {
  count = length(var.task_readable_secret_arns) > 0 ? 1 : 0

  statement {
    sid    = "ReadNamedSecretsAtRuntime"
    effect = "Allow"

    actions = [
      "secretsmanager:GetSecretValue",
      "secretsmanager:DescribeSecret",
    ]

    resources = var.task_readable_secret_arns
  }
}

resource "aws_iam_role_policy" "task_secrets" {
  count = length(var.task_readable_secret_arns) > 0 ? 1 : 0

  name   = "read-secrets"
  role   = aws_iam_role.task.id
  policy = data.aws_iam_policy_document.task_secrets[0].json
}

resource "aws_iam_role_policy_attachment" "task_additional" {
  for_each = var.additional_task_policy_arns

  role       = aws_iam_role.task.name
  policy_arn = each.value
}

# ---------------------------------------------------------------------------
# Task definition and service
# ---------------------------------------------------------------------------

resource "aws_ecs_task_definition" "this" {
  family = "${var.name}-task"

  # awsvpc in both modes, so a task carries its own security group and the
  # database rules read the same whichever way the tasks are hosted. On EC2 this
  # costs an ENI per task, which is why the stack turns on ENI trunking.
  network_mode             = "awsvpc"
  requires_compatibilities = [local.ec2 ? "EC2" : "FARGATE"]
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = var.cpu_architecture
  }

  # Scratch space for a read-only root filesystem. No configuration block means
  # an empty task-scoped volume, which is exactly what is wanted: it is created
  # with the task and discarded with it.
  dynamic "volume" {
    for_each = var.writable_volumes

    content {
      name = volume.key
    }
  }

  container_definitions = jsonencode(local.container_definitions)

  tags = local.tags

  lifecycle {
    # ECS refuses a container whose secret name is also an environment
    # variable name, and says so only at RegisterTaskDefinition — after the
    # cluster, roles and log groups of a new app have already been created.
    # Both maps are fully merged by the caller at this point, so a clash
    # between a value from a secret group and one set by hand, or one derived
    # for the database or cache, is caught here with the names in the message.
    precondition {
      condition     = length(setintersection(keys(var.container_environment), keys(var.container_secrets))) == 0
      error_message = "These names are set as BOTH an environment variable and a secret, which ECS rejects: ${join(", ", sort(setintersection(keys(var.container_environment), keys(var.container_secrets))))}. Remove each one from container_environment; the secret supplies it."
    }

    # chown takes a numeric uid[:gid]. A name would have to exist in the
    # image's /etc/passwd, which is not something the module can check.
    precondition {
      condition     = !local.chown_volumes || (var.container_user != null && can(regex("^[0-9]+(:[0-9]+)?$", var.container_user)))
      error_message = "chown_writable_volumes = true needs container_user as a numeric \"uid\" or \"uid:gid\", got ${var.container_user == null ? "null" : "\"${var.container_user}\""}. That is the owner the init container gives each writable volume."
    }
  }
}

resource "aws_ecs_service" "this" {
  name            = "${var.name}-svc"
  cluster         = aws_ecs_cluster.this.id
  task_definition = aws_ecs_task_definition.this.arn
  desired_count   = var.desired_count

  dynamic "capacity_provider_strategy" {
    for_each = local.capacity_strategy

    content {
      capacity_provider = capacity_provider_strategy.value.capacity_provider
      weight            = capacity_provider_strategy.value.weight
      base              = capacity_provider_strategy.value.base
    }
  }

  # The Service Connect membership group rides along with the service's own,
  # which is what lets every other member's rule above admit these tasks.
  network_configuration {
    subnets          = var.subnet_ids
    security_groups  = concat([aws_security_group.service.id], local.service_connect ? [var.service_connect.security_group_id] : [])
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = var.target_group_arn
    container_name   = var.container_name
    container_port   = var.container_port
  }

  # Caller and endpoint at once: the client alias is what other members dial,
  # and the ingress port override is what keeps the load balancer's traffic,
  # which targets container_port, off the proxy. Turning this on or off
  # replaces every task, since the proxy is added at task start.
  dynamic "service_connect_configuration" {
    for_each = local.service_connect ? [var.service_connect] : []
    iterator = sc

    content {
      enabled   = true
      namespace = sc.value.namespace_arn

      service {
        port_name             = local.port_name
        discovery_name        = sc.value.discovery_name
        ingress_port_override = sc.value.ingress_port

        client_alias {
          dns_name = sc.value.discovery_name
          port     = sc.value.client_port
        }

        timeout {
          per_request_timeout_seconds = sc.value.per_request_timeout_seconds
        }
      }

      log_configuration {
        log_driver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.service_connect[0].name
          "awslogs-region"        = var.region
          "awslogs-stream-prefix" = "proxy"
        }
      }
    }
  }

  # A failing deployment rolls back on its own instead of sitting half-applied.
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  deployment_maximum_percent         = 200
  deployment_minimum_healthy_percent = 100
  health_check_grace_period_seconds  = var.health_check_grace_period_seconds
  enable_execute_command             = true
  propagate_tags                     = "SERVICE"
  wait_for_steady_state              = false

  # Lets the capacity provider strategy above change in place. Without this
  # the provider replaces the service for any strategy change, and the
  # replacement fails on a name the old service is still draining. The cost
  # is a rolling deployment whenever the service resource itself changes,
  # which a task definition change causes anyway.
  force_new_deployment = true

  tags = local.tags

  # Once the autoscaler owns the task count, Terraform must stop fighting it.
  # desired_count is only the starting point; min_count below is the floor, and
  # raising desired_count on an existing service does nothing on its own.
  lifecycle {
    ignore_changes = [desired_count]
  }

  # A task that starts before its execution role can pull or log fails in a way
  # that looks like an image problem. Both forms of the policy are listed; the
  # unused one is an empty list and contributes nothing.
  depends_on = [
    aws_iam_role_policy_attachment.execution_managed,
    aws_iam_role_policy.execution_scoped,
    aws_ecs_cluster_capacity_providers.this,
  ]
}

# ---------------------------------------------------------------------------
# Autoscaling
# ---------------------------------------------------------------------------

resource "aws_appautoscaling_target" "this" {
  count = var.enable_autoscaling ? 1 : 0

  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.this.name}/${aws_ecs_service.this.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  # coalesce, so the floor defaults to the initial count and the two can be
  # pulled apart when an environment wants to scale below where it starts.
  min_capacity = coalesce(var.min_count, var.desired_count)
  max_capacity = var.max_count

  tags = local.tags
}

resource "aws_appautoscaling_policy" "cpu" {
  count = var.enable_autoscaling ? 1 : 0

  name               = "${var.name}-cpu"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.this[0].service_namespace
  resource_id        = aws_appautoscaling_target.this[0].resource_id
  scalable_dimension = aws_appautoscaling_target.this[0].scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = var.cpu_target_utilization
    scale_in_cooldown  = 300
    scale_out_cooldown = 60

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}

resource "aws_appautoscaling_policy" "memory" {
  count = var.enable_autoscaling ? 1 : 0

  name               = "${var.name}-memory"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.this[0].service_namespace
  resource_id        = aws_appautoscaling_target.this[0].resource_id
  scalable_dimension = aws_appautoscaling_target.this[0].scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = var.memory_target_utilization
    scale_in_cooldown  = 300
    scale_out_cooldown = 60

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageMemoryUtilization"
    }
  }
}
