variable "name" {
  description = "Name prefix for the cluster, service, task family and IAM roles."
  type        = string
}

variable "region" {
  description = "Region, used for the awslogs driver configuration."
  type        = string
}

variable "vpc_id" {
  description = "VPC the service security group is created in."
  type        = string
}

variable "subnet_ids" {
  description = "Private app subnets the task ENIs are placed in."
  type        = list(string)
}

variable "target_group_arn" {
  description = "Load balancer target group every task registers into."
  type        = string
}

variable "alb_security_group_id" {
  description = "Security group of the load balancer. The only source allowed to reach the tasks."
  type        = string
}

variable "desired_count" {
  description = "Number of tasks to run behind the load balancer."
  type        = number
  default     = 10

  validation {
    condition     = var.desired_count >= 1
    error_message = "desired_count must be at least 1."
  }
}

variable "container_name" {
  description = "Container name referenced by the load balancer registration."
  type        = string
  default     = "app"
}

variable "container_image" {
  description = "Image to run. Defaults to a public nginx image so the stack is testable end to end."
  type        = string
  default     = "public.ecr.aws/nginx/nginx:stable-alpine"
}

variable "container_port" {
  description = "Port the container listens on. Must match the target group port."
  type        = number
  default     = 8080
}

variable "container_environment" {
  description = "Plain environment variables injected into the container."
  type        = map(string)
  default     = {}
}

variable "container_secrets" {
  description = <<-EOT
    Environment variables sourced from Secrets Manager or SSM, as
    ENV_NAME => valueFrom. For a JSON secret, address a single key with the
    `arn:...:secret:name-AbCdEf:password::` form.
  EOT
  type        = map(string)
  default     = {}
}

variable "scoped_ecr_repository_arns" {
  description = <<-EOT
    ECR repositories this service is allowed to pull from. Empty, the default,
    attaches the AWS managed AmazonECSTaskExecutionRolePolicy, which grants
    image pull on every repository in the account.

    Setting this replaces that managed policy with the same permissions scoped
    to these repositories and to this service's own log groups. Worth doing
    once several services share an account: it is the difference between "this
    task may pull its own image" and "this task may pull anything anyone has
    ever pushed here".

    ecr:GetAuthorizationToken stays on "*" because it takes no resource.
  EOT
  type        = list(string)
  default     = []
}

variable "readonly_root_filesystem" {
  description = <<-EOT
    Mount the container's root filesystem read-only. Anything the process
    writes then has to go to a mounted volume, which is the point: a compromised
    process cannot rewrite its own binaries or drop a payload on disk.

    Off by default because it breaks any image that writes to disk at runtime,
    which includes the placeholder nginx (it wants /var/cache/nginx). Turn it on
    per service once you know the image tolerates it, adding writable_volumes
    for the paths that genuinely need to be written.
  EOT
  type        = bool
  default     = false
}

variable "writable_volumes" {
  description = <<-EOT
    Paths mounted as writable tmpfs-style scratch volumes when the root
    filesystem is read-only, as name => container path. These are ephemeral
    task-scoped volumes: they empty when the task stops.
  EOT
  type        = map(string)
  default     = {}
}

variable "container_user" {
  description = <<-EOT
    User the container process runs as, for example "1000:1000" or "nobody".
    Null uses whatever the image declares, which for a surprising number of
    public images is root. Setting it only works if the image's filesystem
    permissions allow that uid, so it belongs with the image, not the platform.
  EOT
  type        = string
  default     = null
}

variable "chown_writable_volumes" {
  description = <<-EOT
    Chown every writable volume to container_user before the application
    starts. Fargate creates a scratch volume owned by root with mode 755, so
    a process running as any other user gets EACCES on its first write; the
    app usually reports it as a permission error on /tmp or an upload path.

    Implemented as a non-essential init container that runs the app image as
    root, chowns the mounts and exits; the app container depends on its
    success. Needs a numeric container_user, "uid" or "uid:gid".
  EOT
  type        = bool
  default     = false
}

variable "drop_linux_capabilities" {
  description = <<-EOT
    Linux capabilities removed from the container. ["ALL"] is the strict
    setting and is what most application containers can live with, since
    binding a privileged port is the usual reason to need any and the tasks
    here listen above 1024 or behind a load balancer.
  EOT
  type        = list(string)
  default     = []
}

variable "readable_secret_arns" {
  description = "Secret ARNs the task execution role may read when starting a task."
  type        = list(string)
  default     = []
}

variable "additional_task_policy_arns" {
  description = <<-EOT
    Extra policies attached to the task role, for example Kafka and cache
    client access, as label => policy ARN.

    A map rather than a list because each entry becomes a separate attachment,
    and a for_each needs its keys known at plan time. These ARNs belong to IAM
    policies created in the same apply, so they are not: the label is what
    identifies the attachment, and the ARN is filled in at apply.
  EOT
  type        = map(string)
  default     = {}
}

variable "task_cpu" {
  description = "Fargate task CPU units. 256, 512, 1024, 2048 or 4096."
  type        = number
  default     = 512
}

variable "task_memory" {
  description = "Fargate task memory in MiB. Must be a valid pairing with task_cpu."
  type        = number
  default     = 1024
}

variable "cpu_architecture" {
  description = "X86_64 or ARM64. ARM64 is cheaper but the image must be multi-arch."
  type        = string
  default     = "X86_64"

  validation {
    condition     = contains(["X86_64", "ARM64"], var.cpu_architecture)
    error_message = "cpu_architecture must be X86_64 or ARM64."
  }
}

variable "compute_mode" {
  description = <<-EOT
    Where the tasks run.

    "fargate" is serverless: no hosts to patch, priced per task-second. Cheapest
    when utilisation is bursty or low, which is the usual shape of a dev account.

    "ec2" runs the tasks on an autoscaling group of Graviton instances managed by
    an ECS capacity provider. Cheaper once a fleet is busy most of the time,
    because you pay for the instance rather than a per-task premium and can bin
    pack several tasks onto each host. In exchange you own AMI patching, which
    the rolling instance refresh below automates.
  EOT
  type        = string
  default     = "fargate"

  validation {
    condition     = contains(["fargate", "ec2"], var.compute_mode)
    error_message = "compute_mode must be fargate or ec2."
  }
}

# --- Fargate placement -----------------------------------------------------

variable "fargate_on_demand_base" {
  description = "Tasks always placed on on-demand FARGATE before any Spot is used. Ignored when compute_mode is ec2."
  type        = number
  default     = 1
}

variable "fargate_spot_weight" {
  description = "Share of tasks above the base placed on FARGATE_SPOT, relative to fargate_on_demand_weight."
  type        = number
  default     = 0
}

variable "fargate_on_demand_weight" {
  description = "Share of tasks above the base placed on on-demand FARGATE."
  type        = number
  default     = 1
}

# --- EC2 capacity ----------------------------------------------------------

variable "ec2_instance_types" {
  description = <<-EOT
    Instance types the capacity provider's autoscaling group may launch, most
    preferred first. Keep them the same size class: mixing vCPU or memory
    footprints makes the capacity provider's target-capacity maths unreliable.
  EOT
  type        = list(string)
  default     = ["m7g.large", "m6g.large", "r7g.large"]
}

variable "ec2_ami_ssm_parameter" {
  description = "SSM public parameter resolving to the ECS-optimized AMI. Must match cpu_architecture."
  type        = string
  default     = "/aws/service/ecs/optimized-ami/amazon-linux-2023/arm64/recommended/image_id"
}

variable "ec2_min_size" {
  description = "Minimum instances in the capacity provider's autoscaling group."
  type        = number
  default     = 2
}

variable "ec2_max_size" {
  description = "Maximum instances. This is the real ceiling on how far the service can scale out."
  type        = number
  default     = 10
}

variable "ec2_on_demand_base_capacity" {
  description = "Instances always launched on-demand. The floor that survives a Spot reclaim event."
  type        = number
  default     = 1
}

variable "ec2_on_demand_percentage_above_base" {
  description = "Percentage of instances above the base that are on-demand. 0 makes everything above the base Spot."
  type        = number
  default     = 0

  validation {
    condition     = var.ec2_on_demand_percentage_above_base >= 0 && var.ec2_on_demand_percentage_above_base <= 100
    error_message = "ec2_on_demand_percentage_above_base must be between 0 and 100."
  }
}

variable "ec2_target_capacity" {
  description = <<-EOT
    Target percentage utilisation of the fleet the capacity provider aims for.
    100 packs tightest and is cheapest; below 100 keeps spare room so new tasks
    start without waiting for an instance to boot.
  EOT
  type        = number
  default     = 100
}

variable "ec2_root_volume_size" {
  description = "Root EBS volume size per container instance, in GiB."
  type        = number
  default     = 30
}

variable "enable_autoscaling" {
  description = "Track CPU and memory utilisation and scale the task count between desired_count and max_count."
  type        = bool
  default     = true
}

variable "min_count" {
  description = <<-EOT
    Autoscaling floor. Null ties it to desired_count, which is the simple case
    and what the shipped environments use.

    Setting it lower than desired_count is what lets the service start at a
    comfortable size and still scale down when nothing is happening — useful in
    an environment that idles overnight. Setting it equal keeps a fixed
    baseline that autoscaling may only grow.
  EOT
  type        = number
  default     = null
}

variable "max_count" {
  description = "Upper bound for autoscaling. Ignored when enable_autoscaling is false."
  type        = number
  default     = 30
}

variable "cpu_target_utilization" {
  description = "Average CPU percentage the autoscaler aims to hold."
  type        = number
  default     = 60
}

variable "memory_target_utilization" {
  description = "Average memory percentage the autoscaler aims to hold."
  type        = number
  default     = 70
}

variable "log_retention_days" {
  description = "Retention for the application and ECS Exec log groups."
  type        = number
  default     = 30
}

variable "container_insights" {
  description = <<-EOT
    Publish Container Insights metrics for the cluster. They are billed as
    custom metrics — around thirty per cluster with one service, at about
    0.30 USD each a month — so with a cluster per application the cost is
    the number of applications times roughly 10 USD. Off, the AWS/ECS
    utilisation metrics and every alarm built on them keep working;
    RunningTaskCount does not exist, and callers that alarm on it fall back
    to the target group's HealthyHostCount.
  EOT
  type        = bool
  default     = true
}

variable "kms_key_arn" {
  description = "KMS key for the log groups and the ECS Exec session channel."
  type        = string
  default     = null
}

variable "health_check_grace_period_seconds" {
  description = "Grace period before the load balancer health check can kill a new task."
  type        = number
  default     = 60
}

variable "egress_cidrs" {
  description = "Destinations the tasks may open connections to. Needed for image pulls and outbound API calls."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}

variable "task_readable_secret_arns" {
  description = <<-EOT
    Secrets the application may read at runtime with its own task role, as ARNs
    or ArnLike patterns. For an app that calls GetSecretValue itself rather than
    receiving values through container_secrets.

    Empty by default: a task reaches no secret it was not explicitly given.
  EOT
  type        = list(string)
  default     = []
}

variable "container_health_check" {
  description = <<-EOT
    Health check the ECS agent runs inside the container, in the ECS form:
    ["CMD", "node", "-e", "..."] runs the binary directly, ["CMD-SHELL", "..."]
    needs /bin/sh in the image. Null leaves the task definition without one,
    which is also what an image's own HEALTHCHECK instruction amounts to: ECS
    ignores it unless it is repeated here.
  EOT
  type = object({
    command      = list(string)
    interval     = optional(number, 10)
    timeout      = optional(number, 5)
    retries      = optional(number, 3)
    start_period = optional(number, 60)
  })
  default = null
}

variable "service_connect" {
  description = <<-EOT
    Join an ECS Service Connect namespace as both a caller and an endpoint.
    Null, the default, leaves the service exactly as it is without it.

    ECS then adds a proxy container to every task. Outbound, it makes
    http://<discovery_name> (on client_port) resolve inside every member's
    tasks, to a healthy task of this service. Inbound, it listens on
    ingress_port and forwards to the container on 127.0.0.1:container_port.
    The load balancer keeps targeting container_port directly, so public
    traffic never passes through the proxy or its timeout.

    security_group_id is the namespace's membership group: it is attached to
    every task, and this service admits it on ingress_port.

    per_request_timeout_seconds is how long a caller's proxy waits for this
    service to finish a response before answering 504 itself. ECS's own
    default is 15; 0 turns it off. A running task resolves only the endpoints
    that existed when it started.
  EOT
  type = object({
    namespace_arn               = string
    security_group_id           = string
    ingress_port                = number
    discovery_name              = string
    client_port                 = optional(number, 80)
    per_request_timeout_seconds = optional(number, 60)
  })
  default = null

  validation {
    condition     = var.service_connect == null || try(var.service_connect.ingress_port != var.container_port, true)
    error_message = "service_connect.ingress_port must differ from container_port, or load balancer traffic would be routed through the proxy."
  }
}

variable "action_logs" {
  description = <<-EOT
    ECS Action Logs for this cluster: the scheduler's own record of every step
    of a deployment (task launches, registrations, circuit-breaker decisions,
    failure reasons), delivered as CloudWatch vended logs to
    /aws/vendedlogs/ecs/action-logs/<cluster>. Writing there needs one
    account-level CloudWatch Logs resource policy covering that prefix, which
    stacks/20-workload creates; resource_policy_name records it so the
    delivery is created after the policy within one apply.
  EOT
  type = object({
    enabled              = bool
    resource_policy_name = optional(string)
  })
  default = { enabled = false }
}
