variable "name" {
  description = "Name prefix for the instance, its role and its security group."
  type        = string
}

variable "vpc_id" {
  description = "VPC the bastion security group is created in."
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR. Bounds the bastion's database egress to the VPC."
  type        = string
}

variable "subnet_id" {
  description = "Private app subnet to place the bastion in. It never gets a public address."
  type        = string
}

variable "instance_type" {
  description = "Instance type. Graviton by default; pair it with an arm64 AMI."
  type        = string
  default     = "t4g.micro"
}

variable "ami_ssm_parameter" {
  description = "SSM public parameter resolving to the AMI. Must match the instance architecture."
  type        = string
  default     = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

variable "root_volume_size" {
  description = "Root EBS volume size in GiB."
  type        = number
  default     = 20
}

variable "kms_key_arn" {
  description = "KMS key for the root volume and the session log group."
  type        = string
  default     = null
}

variable "data_tier_ports" {
  description = <<-EOT
    Ports the bastion may open towards the data tier, keyed by a label that ends
    up in the rule description. Typically Postgres, the cache and the brokers.
  EOT
  type        = map(number)
  default     = { postgres = 5432 }
}

variable "readable_secret_arns" {
  description = "Secret ARNs the infra team may read from the bastion, typically the database credentials."
  type        = list(string)
  default     = []
}

variable "postgresql_client_package" {
  description = "Package providing psql on Amazon Linux 2023."
  type        = string
  default     = "postgresql16"
}

variable "log_retention_days" {
  description = "Retention for the Session Manager log group."
  type        = number
  default     = 90
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}

# --- Region ----------------------------------------------------------------

variable "region" {
  description = "Region the bastion lives in. Passed in explicitly, like the network module, so no provider lookup is needed to build the Patch Manager bucket ARNs."
  type        = string
}

# --- Session Manager -------------------------------------------------------

variable "session_idle_timeout_minutes" {
  description = "Disconnect an idle session after this many minutes. AWS accepts 1 to 60."
  type        = number
  default     = 20

  validation {
    condition     = var.session_idle_timeout_minutes >= 1 && var.session_idle_timeout_minutes <= 60
    error_message = "session_idle_timeout_minutes must be between 1 and 60."
  }
}

variable "session_max_duration_minutes" {
  description = "Hard ceiling on a single session, idle or not. AWS accepts 1 to 1440."
  type        = number
  default     = 240

  validation {
    condition     = var.session_max_duration_minutes >= 1 && var.session_max_duration_minutes <= 1440
    error_message = "session_max_duration_minutes must be between 1 and 1440."
  }
}

variable "session_shell_profile" {
  description = "Shell commands run when a session opens. Keep it short; it runs before the operator sees a prompt."
  type        = string
  default     = "cd /home/ssm-user 2>/dev/null || cd /tmp; export PS1='[\\u@bastion \\W]$ '; export AWS_RETRY_MODE=standard"
}

variable "manage_account_session_defaults" {
  description = <<-EOT
    Also manage the account-wide SSM-SessionManagerRunShell document, so that a
    session started without naming a document is logged too. This is an
    account-level singleton: with more than one environment in the same account,
    enable it in exactly one of them or the two states will fight over it.
  EOT
  type        = bool
  default     = false
}

variable "port_forward_targets" {
  description = <<-EOT
    Endpoints operators may tunnel to through the bastion, keyed by a short
    label. Each one becomes its own Session document with the host fixed in the
    document, so the tunnel cannot be repointed at another address by whoever
    starts it.
  EOT
  type = map(object({
    host       = string
    port       = number
    local_port = number
  }))
  default = {}
}

variable "create_operator_policy" {
  description = "Create the IAM policy humans need to open a logged session. Attach it to the role your team assumes."
  type        = bool
  default     = true
}

variable "operator_may_read_secrets" {
  description = "Let the operator policy read the database credentials directly, not only from the bastion shell."
  type        = bool
  default     = true
}

# --- Patching --------------------------------------------------------------

variable "enable_patching" {
  description = "Run AWS-RunPatchBaseline on a schedule and report compliance. The user data only patches at first boot."
  type        = bool
  default     = true
}

variable "patch_schedule" {
  description = "Cron or rate expression for the patch association, in UTC."
  type        = string
  default     = "cron(0 3 ? * SUN *)"
}

variable "patch_reboot_option" {
  description = "RebootIfNeeded applies kernel updates; NoReboot leaves them pending until the instance is replaced."
  type        = string
  default     = "RebootIfNeeded"

  validation {
    condition     = contains(["RebootIfNeeded", "NoReboot"], var.patch_reboot_option)
    error_message = "patch_reboot_option must be RebootIfNeeded or NoReboot."
  }
}
