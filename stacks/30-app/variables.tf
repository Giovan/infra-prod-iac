# --- Where the platform is -------------------------------------------------

variable "platform_state_bucket" {
  description = "Bucket holding the stacks/20-workload state this app attaches to."
  type        = string
  default     = "urbaniprod-tfstate-562974826616-us-east-2"
}

variable "platform_state_key" {
  description = "Key of the platform state object, matching stacks/20-workload/backends/<env>.hcl."
  type        = string
  default     = "workload/prod/terraform.tfstate"
}

variable "platform_state_region" {
  description = "Region the platform state bucket lives in."
  type        = string
  default     = "us-east-2"
}

# --- Identity --------------------------------------------------------------

variable "app" {
  description = "Application slug. Names the cluster, service, log groups and every rule this app adds to a shared security group."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,23}$", var.app))
    error_message = "app must be lowercase alphanumeric with hyphens, 2 to 24 characters."
  }
}

# --- Image -----------------------------------------------------------------
#
# The two settings that actually differ between one application and the next.

variable "container_image" {
  description = <<-EOT
    Image to run, with a tag or a digest:

      562974826616.dkr.ecr.us-east-2.amazonaws.com/checkout:prod

    Prefer a digest or an immutable tag over a moving one. With a moving tag,
    `terraform apply` produces no diff after a push and the rollout has to be
    forced with the deploy_command output.
  EOT
  type        = string
}

variable "ecr_repository_arns" {
  description = <<-EOT
    Repositories the execution role may pull from, as ARNs:

      ["arn:aws:ecr:us-east-2:562974826616:repository/checkout"]

    An ARN, not the image URI that container_image takes. Pasting
    "<account>.dkr.ecr.<region>.amazonaws.com/checkout:latest" here produces
    an IAM policy AWS rejects mid-apply, so the shape is checked below.

    Naming them scopes image pull to those repositories instead of attaching
    the AWS managed policy, which allows pulling anything in the account.

    Leave empty for a public image. A repository in another account also needs
    a repository policy over there trusting this one.
  EOT
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for a in var.ecr_repository_arns : can(regex("^arn:aws[a-z-]*:ecr:[a-z0-9-]+:[0-9]{12}:repository/.+$", a))])
    error_message = "Each entry must be an ECR repository ARN like arn:aws:ecr:us-east-2:562974826616:repository/urbani-prod/checkout — not an image URI. Got: ${join(", ", [for a in var.ecr_repository_arns : a if !can(regex("^arn:aws[a-z-]*:ecr:[a-z0-9-]+:[0-9]{12}:repository/.+$", a))])}"
  }
}

# --- Load balancer selection ------------------------------------------------

variable "alb_name" {
  description = <<-EOT
    Which load balancer this app attaches to: "default" uses the platform's
    primary ALB; any other value must be a key in additional_albs from the
    platform stack. Each ALB is an independent ingress point with its own
    security group, DNS name and CloudWatch metrics.

    Use this in production to isolate app groups — for example, customer-facing
    apps on one ALB, payment processing on another — so a surge or
    misconfiguration in one group cannot affect the others.
  EOT
  type        = string
  default     = "default"
}

# --- Routing ---------------------------------------------------------------

variable "host_headers" {
  description = "Host names this app answers on. Testable before DNS exists with curl -H \"Host: ...\"."
  type        = list(string)
}

variable "path_patterns" {
  description = "Optional path conditions, ANDed with the host condition."
  type        = list(string)
  default     = []
}

variable "listener_rule_priority" {
  description = "Unique position in the shared listener's rule list. Keep the allocations recorded in this directory's README."
  type        = number
}

variable "container_port" {
  description = "Port the container listens on. Must be one of the platform's alb_target_ports."
  type        = number
  default     = 8080
}

variable "health_check_path" {
  description = "Path the target group probes. Must answer 2xx/3xx without authentication."
  type        = string
  default     = "/"
}

variable "health_check_matcher" {
  description = "HTTP status codes counted as healthy."
  type        = string
  default     = "200-399"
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
  description = "Task CPU units: 256, 512, 1024, 2048 or 4096."
  type        = number
  default     = 512
}

variable "task_memory" {
  description = "Task memory in MiB, in a valid pairing with task_cpu."
  type        = number
  default     = 1024
}

variable "compute_mode" {
  description = "fargate or ec2."
  type        = string
  default     = "fargate"
}

variable "cpu_architecture" {
  description = <<-EOT
    ARM64 or X86_64. It must match an architecture the image was built for:
    a task whose architecture the image lacks does not fail at deploy, it
    starts and every container dies with "Exec format error".

    ARM64 (Graviton) by default: about 20% cheaper on Fargate, roughly $4.70
    per app per month at two small tasks. It works because the image
    pipelines (tools/ecr-pipelines) build every image for linux/amd64 AND
    linux/arm64 under one tag, so Fargate pulls the arm64 half and a
    developer's x86 laptop pulls the amd64 half from the same tag.

    Before the first ARM64 deploy of an app, confirm its image really carries
    both — `docker buildx imagetools inspect <image>` or the build log's last
    step — or the tasks will loop. An image built by the old managed
    ECRBuildAndPublish action is amd64 only; set X86_64 for that app until
    its pipeline has been migrated and has run once.
  EOT
  type        = string
  default     = "ARM64"

  validation {
    condition     = contains(["X86_64", "ARM64"], var.cpu_architecture)
    error_message = "cpu_architecture must be X86_64 or ARM64."
  }
}

variable "fargate_on_demand_base" {
  description = "Tasks pinned to on-demand before any Spot is used."
  type        = number
  default     = 1
}

variable "fargate_on_demand_weight" {
  description = "On-demand share above the base."
  type        = number
  default     = 0
}

variable "fargate_spot_weight" {
  description = "Spot share above the base."
  type        = number
  default     = 1
}

variable "health_check_grace_period_seconds" {
  description = "Grace before the health check may kill a starting task. Raise it for an app that migrates on boot."
  type        = number
  default     = 60
}

# --- Application inputs ----------------------------------------------------

variable "container_environment" {
  description = "Plain environment variables. Merged over the ones derived for the shared data stores, so these win on a name clash."
  type        = map(string)
  default     = {}
}

variable "container_secrets" {
  description = "Secret-sourced environment variables, as ENV_NAME => \"<secret arn>:<json key>::\"."
  type        = map(string)
  default     = {}

  # A plain value here ("false", "", a URL) is not caught by Terraform's type
  # system and fails halfway through an apply: IAM rejects the derived read
  # policy ("Resource false must be in ARN format") and ECS rejects the task
  # definition ("secret.valueFrom should not be null or empty"), after the old
  # task definition is already gone. Plain values go in container_environment.
  validation {
    condition = alltrue([
      for v in values(var.container_secrets) : can(regex("^arn:aws[a-z-]*:(secretsmanager|ssm):", v))
    ])
    error_message = "container_secrets values must be Secrets Manager or SSM parameter ARNs. Not ARNs: ${join(", ", [for k, v in var.container_secrets : "${k} = \"${v}\"" if !can(regex("^arn:aws[a-z-]*:(secretsmanager|ssm):", v))])}. Put plain values in container_environment instead."
  }
}

variable "extra_readable_secret_arns" {
  description = "Secrets the execution role may resolve, beyond the attached databases'. Anything referenced in container_secrets must be listed here."
  type        = list(string)
  default     = []
}

variable "extra_task_policy_arns" {
  description = "Further policies on the task role, as label => ARN. Cache and Kafka client policies are added automatically."
  type        = map(string)
  default     = {}
}

# --- Shared data tier ------------------------------------------------------

variable "database_access" {
  description = <<-EOT
    Platform Postgres instances this app may reach, by key — ["primary"], or
    ["primary", "reporting"]. Each produces <KEY>_DB_* environment variables
    and a password resolved from Secrets Manager at task start.

    Empty means the app gets no database credentials and no route to Postgres.
  EOT
  type        = list(string)
  default     = []
}

variable "enable_cache_access" {
  description = "Reach the shared Valkey. Adds the security group rule, the IAM client policy and the REDIS_* variables."
  type        = bool
  default     = false
}

variable "enable_kafka_access" {
  description = "Reach the shared MSK. Adds the security group rule, the IAM client policy and the KAFKA_* variables."
  type        = bool
  default     = false
}

# --- Secrets the app fetches itself -----------------------------------------
#
# Two different mechanisms, and it matters which one an app uses:
#
#   container_secrets          the execution role resolves the value and sets
#                              it in the environment before the process starts.
#                              A missing secret fails the deployment.
#   readable_secret_prefixes   the task role is allowed to call GetSecretValue
#                              at runtime, and the application fetches for
#                              itself. Needed by an app that loads grouped
#                              secrets on boot; a missing secret fails the
#                              request, not the deploy.

variable "readable_secret_prefixes" {
  description = <<-EOT
    Secrets Manager name prefixes this app's task role may read at runtime,
    for example ["prod/urbaniApp/"]. Every secret under a listed prefix is
    readable, including ones created later — which is the point when
    configuration is grouped and groups keep being added.

    A Secrets Manager ARN ends in a random six-character suffix, so the
    prefix is matched with a wildcard and "prod/urbaniApp/" covers
    "prod/urbaniApp/DB-xxUFtk" as well as any group added next week.

    Keep prefixes narrow. Everything matching is readable for as long as the
    task runs, unlike container_secrets which is resolved once at start.
  EOT
  type        = list(string)
  default     = []
}

variable "readable_secret_arns" {
  description = "Individual secrets the task role may read at runtime, as full ARNs, when a prefix would be too broad."
  type        = list(string)
  default     = []
}

# --- Hardening -------------------------------------------------------------

variable "readonly_root_filesystem" {
  description = "Mount the container root read-only. Recommended; needs writable_volumes for anything the app writes."
  type        = bool
  default     = false
}

variable "writable_volumes" {
  description = "Ephemeral scratch mounts when the root is read-only, as name => path."
  type        = map(string)
  default     = {}
}

variable "container_user" {
  description = "User the process runs as, e.g. \"1000:1000\". Null uses the image default, often root."
  type        = string
  default     = null
}

variable "chown_writable_volumes" {
  description = "Chown each writable volume to container_user before the app starts. Fargate creates them owned by root; an app that logs EACCES on one needs this."
  type        = bool
  default     = false
}

variable "drop_linux_capabilities" {
  description = "Capabilities to drop. [\"ALL\"] suits anything not binding a privileged port."
  type        = list(string)
  default     = []
}

variable "egress_cidrs" {
  description = "Where the tasks may connect outbound. Narrowing this is the most useful per-app hardening available."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

# --- Deploying from GitHub Actions ------------------------------------------
#
# A workflow in the named repository assumes <name>-deploy through OIDC: a
# token GitHub signed, traded for an hour of the role, nothing stored anywhere.
# The platform owns the identity provider and the organization the trust is
# pinned to; each app only names its repository.

variable "github_repository" {
  description = <<-EOT
    Repository that deploys this app, name only — "checkout", not
    "urbani/checkout". Creates the deploy role and prints, in `make app-output`,
    the workflow to commit. Null creates nothing.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.github_repository == null || can(regex("^[A-Za-z0-9_.-]{1,100}$", var.github_repository))
    error_message = "github_repository is the repository name alone, without the organization."
  }
}

variable "github_deploy_environments" {
  description = "GitHub environments whose jobs may deploy. Null means one named after the platform's environment (prod). Give that environment required reviewers in GitHub and it becomes the manual gate."
  type        = list(string)
  default     = null
}

variable "github_deploy_branches" {
  description = "Branches whose jobs may deploy without an environment. Empty by default; prefer environments."
  type        = list(string)
  default     = []
}

# --- Observability ---------------------------------------------------------

variable "log_retention_days" {
  description = "Retention for this app's log groups. Null follows the platform's setting."
  type        = number
  default     = null
}

variable "container_insights" {
  description = "Container Insights on this app's cluster. Null follows the platform's setting; container_insights in stacks/20-workload/envs/prod.tfvars says what it costs."
  type        = bool
  default     = null
}

variable "alarm_evaluation_periods" {
  description = "Five-minute periods a metric must stay bad before its alarm fires."
  type        = number
  default     = 3
}

variable "alarm_cpu_percent" {
  description = "Service CPU that raises an alarm."
  type        = number
  default     = 90
}

variable "alarm_memory_percent" {
  description = "Service memory that raises an alarm."
  type        = number
  default     = 90
}

variable "alarm_target_5xx_count" {
  description = "Target 5xx responses per period that raise an alarm."
  type        = number
  default     = 100
}

variable "tags" {
  description = "Extra tags merged into everything this stack creates."
  type        = map(string)
  default     = {}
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

variable "enable_action_logs" {
  description = "ECS Action Logs for this app's cluster. Null follows the platform (enable_ecs_action_logs in stacks/20-workload), which also owns the resource policy the delivery needs; an app cannot turn this on before the platform has."
  type        = bool
  default     = null
}

variable "enable_service_connect" {
  description = <<-EOT
    Join the platform's Service Connect namespace: other apps reach this one
    as http://<app> from inside the VPC, and this one reaches them the same
    way, without the NAT gateway or Cloudflare in the path. No effect until
    stacks/20-workload is applied with enable_service_connect = true; from
    then on every app joins on its next apply. false keeps an app reachable
    only through the load balancer, and unable to resolve the others' names.
  EOT
  type        = bool
  default     = true
}

variable "service_connect_timeout_seconds" {
  description = "How long another app's proxy waits for this app to finish a response before answering 504 itself. ECS's default is 15; 60 matches what the load balancer's idle timeout allows the public path. 0 waits indefinitely."
  type        = number
  default     = 60
}
