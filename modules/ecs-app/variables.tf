# --- Identity --------------------------------------------------------------

variable "name" {
  description = "Fully qualified name prefix for everything this module creates, typically <project>-<env>-<app>."
  type        = string
}

variable "app" {
  description = "Short application slug. Appears in tags and alarm names, and is what distinguishes one app's rules from another's on a shared security group."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,23}$", var.app))
    error_message = "app must be lowercase alphanumeric with hyphens, 2 to 24 characters."
  }
}

variable "region" {
  description = "Region, for the awslogs driver and alarm dimensions."
  type        = string
}

# --- Platform handles ------------------------------------------------------
#
# Everything below is read out of the shared stack's state rather than
# rediscovered, so an app cannot accidentally attach itself to the wrong VPC.

variable "vpc_id" {
  description = "Shared VPC."
  type        = string
}

variable "subnet_ids" {
  description = "Private app subnets the task ENIs are placed in."
  type        = list(string)
}

variable "alb_security_group_id" {
  description = "Shared load balancer security group. The only source allowed to reach these tasks."
  type        = string
}

variable "alb_listener_arn" {
  description = "Listener the host rule is attached to. The HTTPS one when the platform has a certificate, otherwise port 80."
  type        = string
}

variable "alb_arn_suffix" {
  description = "Shared load balancer ARN suffix, which is how CloudWatch names it in the target-group alarm dimensions."
  type        = string
}

variable "kms_key_arn" {
  description = "Workload KMS key, for the log groups and the ECS Exec channel."
  type        = string
  default     = null
}

# --- Routing ---------------------------------------------------------------

variable "host_headers" {
  description = <<-EOT
    Host names this application answers on, for example
    ["checkout.qa.urbani.mx"]. Each becomes a condition on the listener rule.

    Before DNS exists these are still testable — the rule matches the Host
    header, not the address you connected to:

      curl -H "Host: checkout.qa.urbani.mx" http://<alb-dns-name>/
  EOT
  type        = list(string)

  validation {
    condition     = length(var.host_headers) > 0
    error_message = "At least one host header is required; it is what routes traffic to this app rather than the platform's default service."
  }
}

variable "path_patterns" {
  description = "Optional path conditions, ANDed with the host condition. Empty means the whole host routes here."
  type        = list(string)
  default     = []
}

variable "listener_rule_priority" {
  description = <<-EOT
    Position in the listener's rule list, 1 to 50000, and unique across every
    app on this load balancer.

    Deliberately explicit rather than derived: two stacks computing a priority
    independently will eventually collide, and the failure surfaces at apply
    time on whichever app was applied second. Keep the allocations written down
    — stacks/30-app/envs is as good a place as any.
  EOT
  type        = number

  validation {
    condition     = var.listener_rule_priority >= 1 && var.listener_rule_priority <= 50000
    error_message = "listener_rule_priority must be between 1 and 50000."
  }
}

variable "health_check_path" {
  description = "Path the target group probes. It must return 2xx or 3xx without authentication."
  type        = string
  default     = "/"
}

variable "health_check_matcher" {
  description = "HTTP status codes counted as healthy."
  type        = string
  default     = "200-399"
}

variable "deregistration_delay" {
  description = "Seconds the target group waits for in-flight requests before removing a task."
  type        = number
  default     = 30
}

# --- Container -------------------------------------------------------------

variable "container_image" {
  description = "Image to run, including the tag or digest. This is the input that changes from app to app."
  type        = string
}

variable "ecr_repository_arns" {
  description = <<-EOT
    Repositories the execution role may pull from. Naming them replaces the
    account-wide managed pull policy with one scoped to these repositories.

    Empty falls back to the AWS managed policy, which is what a public image
    needs — a task pulling from public.ecr.aws still needs the managed policy's
    log permissions.

    A repository in another account also needs a repository policy over there
    allowing this account; scoping here does not grant cross-account access by
    itself.
  EOT
  type        = list(string)
  default     = []
}

variable "container_port" {
  description = "Port the container listens on. Must be one of the platform's alb_target_ports, or the load balancer cannot reach it."
  type        = number
  default     = 8080
}

variable "container_environment" {
  description = "Plain environment variables, merged over the ones this module derives for the shared data stores."
  type        = map(string)
  default     = {}
}

variable "container_secrets" {
  description = "Secret-sourced environment variables, as ENV_NAME => valueFrom. Merged over the derived database entries."
  type        = map(string)
  default     = {}
}

variable "extra_readable_secret_arns" {
  description = "Further secrets the execution role may resolve at task start, beyond the databases this app attaches to."
  type        = list(string)
  default     = []
}

variable "extra_task_policy_arns" {
  description = "Further IAM policies attached to the task role, as label => ARN. The cache and Kafka client policies are added automatically when those are enabled."
  type        = map(string)
  default     = {}
}

# --- Sizing ----------------------------------------------------------------

variable "desired_count" {
  description = "Tasks at creation."
  type        = number
  default     = 2
}

variable "min_count" {
  description = "Autoscaling floor. Null ties it to desired_count."
  type        = number
  default     = null
}

variable "max_count" {
  description = "Autoscaling ceiling, and the cost ceiling."
  type        = number
  default     = 6
}

variable "task_cpu" {
  description = "Task CPU units."
  type        = number
  default     = 512
}

variable "task_memory" {
  description = "Task memory in MiB."
  type        = number
  default     = 1024
}

variable "cpu_architecture" {
  description = "X86_64 or ARM64. ARM64 is cheaper, and requires the image to be built for it."
  type        = string
  default     = "ARM64"
}

variable "compute_mode" {
  description = "fargate or ec2. Fargate is almost always right for an app that idles between test runs."
  type        = string
  default     = "fargate"
}

variable "fargate_on_demand_base" {
  description = "Tasks pinned to on-demand before any Spot is used."
  type        = number
  default     = 1
}

variable "fargate_on_demand_weight" {
  description = "On-demand share of the tasks above the base."
  type        = number
  default     = 0
}

variable "fargate_spot_weight" {
  description = "Spot share of the tasks above the base."
  type        = number
  default     = 1
}

variable "health_check_grace_period_seconds" {
  description = "Grace period before the load balancer health check may kill a starting task. Raise it for an app that migrates on boot."
  type        = number
  default     = 60
}

# --- Hardening -------------------------------------------------------------

variable "readonly_root_filesystem" {
  description = "Mount the container root filesystem read-only. Recommended, and requires the image to write only to writable_volumes."
  type        = bool
  default     = false
}

variable "writable_volumes" {
  description = "Ephemeral scratch mounts for a read-only root filesystem, as name => path. A typical set is { tmp = \"/tmp\" }."
  type        = map(string)
  default     = {}
}

variable "container_user" {
  description = "User the process runs as, for example \"1000:1000\". Null uses the image default, which is often root."
  type        = string
  default     = null
}

variable "chown_writable_volumes" {
  description = "Hand each writable volume to container_user before the app starts. Fargate creates them owned by root, which any other user cannot write to."
  type        = bool
  default     = false
}

variable "drop_linux_capabilities" {
  description = "Linux capabilities to remove. [\"ALL\"] suits any app that does not bind a privileged port."
  type        = list(string)
  default     = []
}

variable "egress_cidrs" {
  description = <<-EOT
    Where the tasks may open outbound connections. The default is everywhere,
    which is what an app needs to pull dependencies or call a third-party API.

    Narrowing it is the single most useful hardening step available here, and
    the reason it is a per-app input: the platform cannot know which external
    services one application legitimately talks to.
  EOT
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

# --- Shared data tier ------------------------------------------------------

variable "databases" {
  description = <<-EOT
    Platform Postgres instances this app may reach, keyed as the shared stack
    exposes them. Each entry produces <KEY>_DB_HOST/PORT/NAME/USER environment
    variables and a <KEY>_DB_PASSWORD resolved from Secrets Manager, matching
    exactly what the platform's own service receives.

    Pass only the databases the app actually uses. An entry here is a security
    group rule and a credential grant.
  EOT
  type = map(object({
    address    = string
    port       = number
    db_name    = string
    username   = string
    secret_arn = string
  }))
  default = {}
}

variable "database_security_group_id" {
  description = "Shared Postgres security group. Required when databases is non-empty."
  type        = string
  default     = null
}

variable "cache" {
  description = "Valkey handles from the platform, or null to leave this app without cache access."
  type = object({
    endpoint          = string
    port              = number
    user              = string
    security_group_id = string
    client_policy_arn = string
  })
  default = null
}

variable "kafka" {
  description = "MSK handles from the platform, or null to leave this app without broker access."
  type = object({
    bootstrap_brokers = string
    port              = number
    security_group_id = string
    client_policy_arn = string
  })
  default = null
}

# --- Observability ---------------------------------------------------------

variable "alert_topic_arn" {
  description = "Shared alert topic every alarm publishes to. Null creates the alarms with no action, which is rarely what you want."
  type        = string
  default     = null
}

variable "log_retention_days" {
  description = "Retention for this app's log groups."
  type        = number
  default     = 30
}

variable "container_insights" {
  description = "Publish Container Insights metrics for this app's cluster. Off, the tasks-below-floor alarm reads the target group's HealthyHostCount instead of RunningTaskCount. See the ecs-service module for the cost."
  type        = bool
  default     = true
}

variable "alarm_evaluation_periods" {
  description = "Five-minute periods a metric must stay bad before its alarm fires."
  type        = number
  default     = 3
}

variable "alarm_cpu_percent" {
  description = "Service CPU utilisation that raises an alarm."
  type        = number
  default     = 90
}

variable "alarm_memory_percent" {
  description = "Service memory utilisation that raises an alarm."
  type        = number
  default     = 90
}

variable "alarm_target_5xx_count" {
  description = "Target-generated 5xx responses in a period that raise an alarm."
  type        = number
  default     = 100
}

variable "tags" {
  description = "Tags merged into everything this module creates."
  type        = map(string)
  default     = {}
}

# --- Deploying from GitHub Actions ------------------------------------------

variable "github_oidc" {
  description = "The platform's GitHub identity provider and the organization it is pinned to, from the platform output. Null when the platform has none."
  type = object({
    provider_arn    = string
    organization    = string
    organization_id = optional(string)
  })
  default = null
}

variable "github_repository" {
  description = <<-EOT
    Repository that deploys this app, name only — "checkout", never
    "org/checkout": the organization comes from the platform and cannot be
    overridden per app. Creates <name>-deploy, a role a workflow in that
    repository assumes through OIDC. Null creates nothing.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.github_repository == null || can(regex("^[A-Za-z0-9_.-]{1,100}$", var.github_repository))
    error_message = "github_repository is the repository name alone: letters, digits, dots, underscores and hyphens."
  }
}

variable "github_deploy_environments" {
  description = "GitHub environments whose jobs may assume the deploy role. An environment can require reviewers, which makes it the manual gate in front of QA."
  type        = list(string)
  default     = []
}

variable "github_deploy_branches" {
  description = "Branches whose jobs may assume the role directly, without an environment. Prefer environments; a branch rule trusts every push to it."
  type        = list(string)
  default     = []
}

variable "task_readable_secret_arns" {
  description = "Secrets the application reads at runtime with its task role, as ARNs or patterns. Distinct from container_secrets, which the execution role injects before the process starts."
  type        = list(string)
  default     = []
}

variable "container_health_check" {
  description = <<-EOT
    Have ECS probe the container itself, on top of the load balancer's check.
    Null (the default) adds nothing. Otherwise a preset builds the command from
    the tool the image carries, against container_port and health_check_path:

      { runtime = "node" }   node -e with http.get; the Node images (no shell)
      { runtime = "wget" }   busybox wget; the Alpine Go image
      { runtime = "curl" }   curl -f
      { command = ["CMD", ...] }   anything else, in the ECS form

    path overrides health_check_path for the probe only. interval, timeout,
    retries and start_period are seconds, defaulting to 10, 5, 3 and 60; a
    failure inside start_period is ignored, so a slow boot does not count.
  EOT
  type = object({
    runtime      = optional(string)
    command      = optional(list(string))
    path         = optional(string)
    interval     = optional(number, 10)
    timeout      = optional(number, 5)
    retries      = optional(number, 3)
    start_period = optional(number, 60)
  })
  default = null

  validation {
    condition     = var.container_health_check == null || try(var.container_health_check.command != null || contains(["node", "wget", "curl"], var.container_health_check.runtime), false)
    error_message = "container_health_check needs runtime = \"node\", \"wget\" or \"curl\", or an explicit command list."
  }
}

variable "action_logs" {
  description = "ECS Action Logs for this app's cluster; see the ecs-service module. The app stack derives it from the platform."
  type = object({
    enabled              = bool
    resource_policy_name = optional(string)
  })
  default = { enabled = false }
}

variable "service_connect" {
  description = "The platform's Service Connect namespace, which this app joins as caller and endpoint under its slug, http://<app>. Null keeps it reachable only through the load balancer. See the ecs-service module; the app stack derives it from the platform."
  type = object({
    namespace_arn               = string
    security_group_id           = string
    ingress_port                = number
    per_request_timeout_seconds = optional(number, 60)
  })
  default = null
}
