# ---------------------------------------------------------------------------
# One application on the UrbaniQA platform
#
# The platform — VPC, load balancer, Postgres, Valkey, MSK, bastion, KMS key,
# alert topic — is built once by stacks/20-workload. This stack is applied once
# per application, with its own state, so an app can be created, redeployed and
# destroyed without any other app or the platform itself being in the plan.
#
#   make app-apply APP=checkout
#
# Everything the app needs from the platform arrives through one remote state
# read. Nothing here creates shared infrastructure; it only attaches to it.
# ---------------------------------------------------------------------------

locals {
  platform = data.terraform_remote_state.platform.outputs.platform

  # <project>-<environment>-<app>, so an app's resources sort next to the
  # platform's and carry the same prefix a reader already recognises.
  name_prefix = "${local.platform.name_prefix}-${var.app}"

  common_tags = merge(var.tags, {
    project     = local.platform.project
    environment = local.platform.environment
    app         = var.app
    managed_by  = "terraform"
    stack       = "30-app"
  })

  # container_image and ecr_repository_arns have to name the same repository:
  # the first says what to pull, the second is the only thing the execution
  # role may pull. Disagreeing gives a 403 at task start that reads like a
  # missing image, long after the apply reported success.
  image_is_ecr = can(regex("^[0-9]{12}\\.dkr\\.ecr\\.[a-z0-9-]+\\.amazonaws\\.com/", var.container_image))
  image_repository = (local.image_is_ecr
    ? regex("^[0-9]{12}\\.dkr\\.ecr\\.[a-z0-9-]+\\.amazonaws\\.com/([^:@]+)", var.container_image)[0]
  : null)
  scoped_repositories = [for a in var.ecr_repository_arns : regex("repository/(.+)$", a)[0]]

  # A Secrets Manager ARN carries a random six-character suffix, so a prefix is
  # matched as <prefix>* rather than by exact name. This is what lets a group
  # added later be readable without another apply.
  task_readable_secret_arns = concat(
    [for p in var.readable_secret_prefixes : "arn:aws:secretsmanager:${local.platform.region}:${local.platform.account_id}:secret:${p}*"],
    var.readable_secret_arns,
  )

  # Only the databases this app named, resolved from the platform's set. An
  # unknown key is caught by the precondition below rather than silently
  # producing an app with no database.
  databases = {
    for key in var.database_access : key => local.platform.databases.instances[key]
    if contains(keys(local.platform.databases.instances), key)
  }

  # try(): a platform state from before this output existed reads as having
  # no namespace, so nothing changes until the platform has been applied.
  platform_service_connect = try(local.platform.service_connect, null)

  # Resolve which ALB this app attaches to. "default" uses the platform's
  # primary ALB; anything else looks up the named ALB from additional_albs.
  # A platform state from before additional_albs existed reads as empty.
  platform_additional_albs = try(local.platform.additional_albs, {})

  selected_alb = var.alb_name == "default" ? local.platform.alb : local.platform_additional_albs[var.alb_name]
}

module "app" {
  source = "../../modules/ecs-app"

  name   = local.name_prefix
  app    = var.app
  region = local.platform.region

  vpc_id     = local.platform.vpc_id
  subnet_ids = local.platform.app_subnet_ids

  alb_security_group_id = local.selected_alb.security_group_id
  alb_listener_arn      = local.selected_alb.listener_arn
  alb_arn_suffix        = local.selected_alb.arn_suffix

  kms_key_arn        = local.platform.kms_key_arn
  log_retention_days = coalesce(var.log_retention_days, local.platform.log_retention_days)
  # try(): a platform state applied before this output existed reads as on,
  # which is what those clusters actually have.
  container_insights = coalesce(var.container_insights, try(local.platform.container_insights, true))
  # Off until the platform has been applied with the resource policy: a
  # platform state from before this output reads as disabled.
  action_logs = {
    enabled              = try(local.platform.ecs_action_logs.enabled, false) && coalesce(var.enable_action_logs, true)
    resource_policy_name = try(local.platform.ecs_action_logs.resource_policy_name, null)
  }
  alert_topic_arn = local.platform.alert_topic_arn

  # --- Calls from and to other apps -----------------------------------------
  #
  # Inside the VPC, as http://<app>; see enable_service_connect.

  service_connect = var.enable_service_connect && local.platform_service_connect != null ? {
    namespace_arn               = local.platform_service_connect.namespace_arn
    security_group_id           = local.platform_service_connect.security_group_id
    ingress_port                = local.platform_service_connect.port
    per_request_timeout_seconds = var.service_connect_timeout_seconds
  } : null

  # --- Routing -------------------------------------------------------------

  host_headers           = var.host_headers
  path_patterns          = var.path_patterns
  listener_rule_priority = var.listener_rule_priority
  health_check_path      = var.health_check_path
  health_check_matcher   = var.health_check_matcher

  # --- Container -----------------------------------------------------------

  container_image     = var.container_image
  ecr_repository_arns = var.ecr_repository_arns
  container_port      = var.container_port

  container_environment      = var.container_environment
  container_secrets          = var.container_secrets
  extra_readable_secret_arns = var.extra_readable_secret_arns
  extra_task_policy_arns     = var.extra_task_policy_arns
  task_readable_secret_arns  = local.task_readable_secret_arns

  # --- Sizing --------------------------------------------------------------

  desired_count = var.desired_count
  min_count     = var.min_count
  max_count     = var.max_count
  task_cpu      = var.task_cpu
  task_memory   = var.task_memory

  compute_mode                      = var.compute_mode
  cpu_architecture                  = var.cpu_architecture
  fargate_on_demand_base            = var.fargate_on_demand_base
  fargate_on_demand_weight          = var.fargate_on_demand_weight
  fargate_spot_weight               = var.fargate_spot_weight
  health_check_grace_period_seconds = var.health_check_grace_period_seconds
  container_health_check            = var.container_health_check

  # --- Hardening -----------------------------------------------------------

  readonly_root_filesystem = var.readonly_root_filesystem
  writable_volumes         = var.writable_volumes
  container_user           = var.container_user
  chown_writable_volumes   = var.chown_writable_volumes
  drop_linux_capabilities  = var.drop_linux_capabilities
  egress_cidrs             = var.egress_cidrs

  # --- Shared data tier ----------------------------------------------------
  #
  # Each of these is both a security group rule and a credential grant, so an
  # app that names nothing here reaches nothing.

  databases                  = local.databases
  database_security_group_id = local.platform.databases.security_group_id

  cache = var.enable_cache_access ? local.platform.cache : null
  kafka = var.enable_kafka_access ? local.platform.kafka : null

  # --- CI ------------------------------------------------------------------
  #
  # try(): a platform applied before it exposed github_oidc reads as having
  # none, and the guard below says what to do about it.

  github_oidc                = try(local.platform.github_oidc, null)
  github_repository          = var.github_repository
  github_deploy_environments = var.github_deploy_environments != null ? var.github_deploy_environments : [local.platform.environment]
  github_deploy_branches     = var.github_deploy_branches

  # --- Alarms --------------------------------------------------------------

  alarm_evaluation_periods = var.alarm_evaluation_periods
  alarm_cpu_percent        = var.alarm_cpu_percent
  alarm_memory_percent     = var.alarm_memory_percent
  alarm_target_5xx_count   = var.alarm_target_5xx_count

  tags = local.common_tags
}

# ---------------------------------------------------------------------------
# Plan-time guards
#
# Preconditions rather than a check block: a failed check is a warning and the
# apply proceeds, whereas a failed precondition stops the plan. Each fails
# before anything is created, with a message that names the fix. The
# alternative is an apply that succeeds and produces a service the load
# balancer silently never reaches, which is a much worse afternoon.
# ---------------------------------------------------------------------------

resource "terraform_data" "configuration_guard" {
  lifecycle {
    precondition {
      condition     = var.alb_name == "default" || contains(keys(local.platform_additional_albs), var.alb_name)
      error_message = "alb_name \"${var.alb_name}\" is not \"default\" and is not one of the platform's additional_albs (${join(", ", keys(local.platform_additional_albs))}). Add it to additional_albs in stacks/20-workload/envs/<env>.tfvars and apply the platform first."
    }

    precondition {
      condition     = contains(local.selected_alb.target_ports, var.container_port)
      error_message = "container_port ${var.container_port} is not one of the selected ALB's target_ports (${join(", ", [for p in local.selected_alb.target_ports : tostring(p)])}). The load balancer has no egress rule for it, so health checks would fail. Add the port to the ALB's target_ports in stacks/20-workload and apply the platform first."
    }

    precondition {
      condition     = !var.enable_service_connect || try(local.platform_service_connect.port, null) != var.container_port
      error_message = "container_port ${var.container_port} is the platform's service_connect_port, where the Service Connect proxy listens inside the task. Pick another container_port, or change service_connect_port in stacks/20-workload/envs/qa.tfvars."
    }

    precondition {
      condition     = length(setsubtract(var.database_access, keys(local.platform.databases.instances))) == 0
      error_message = "database_access names ${join(", ", setsubtract(var.database_access, keys(local.platform.databases.instances)))}, which the platform does not have. Available: ${join(", ", keys(local.platform.databases.instances))}."
    }

    precondition {
      condition     = !var.enable_cache_access || local.platform.cache != null
      error_message = "enable_cache_access is true but the platform was built with enable_cache = false. There is no cache to attach to."
    }

    precondition {
      condition     = !var.enable_kafka_access || local.platform.kafka != null
      error_message = "enable_kafka_access is true but the platform was built with enable_kafka = false. There is no cluster to attach to."
    }

    precondition {
      condition     = !local.image_is_ecr || length(var.ecr_repository_arns) == 0 || contains(local.scoped_repositories, local.image_repository)
      error_message = "container_image pulls from ECR repository \"${local.image_repository}\", but ecr_repository_arns only allows ${join(", ", local.scoped_repositories)}. The execution role cannot pull it, and the task fails with a 403 that looks like a missing image. Correct whichever of the two is wrong."
    }

    precondition {
      condition     = var.github_repository == null || try(local.platform.github_oidc, null) != null
      error_message = "github_repository is set but the platform has no GitHub OIDC provider yet. Set enable_github_oidc = true and github_organization in stacks/20-workload/envs/qa.tfvars, apply the platform, then this app."
    }
  }
}
