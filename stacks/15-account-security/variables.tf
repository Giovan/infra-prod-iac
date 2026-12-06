variable "account_id" {
  description = "Account this baseline protects. Required, and checked against the credentials before anything is created."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "account_id must be a 12 digit AWS account id."
  }
}

variable "region" {
  description = "Home region. The trail and GuardDuty cover every region; this is where their log group, alarms and topic live."
  type        = string
  default     = "us-east-2"
}

variable "name" {
  description = "Name prefix for everything here. Account-scoped, so it does not carry an environment."
  type        = string
  default     = "urbaniqa-security"
}

variable "account_alias" {
  description = "Sign-in alias for the account, or null."
  type        = string
  default     = "urbani-qa"
}

# --- Alerting --------------------------------------------------------------

variable "alert_emails" {
  description = <<-EOT
    Addresses on the security alert topic. This is a different audience from
    the workload's operational alarms — a root login at 3am goes to whoever
    is on the hook for security, not to whoever is on call for the load
    balancer — which is why it is a separate topic on a separate key.

    Each address must click a confirmation link. Until somebody does, every
    alarm below fires into a topic nobody hears.
  EOT
  type        = list(string)
  default     = []
}

# --- CloudTrail ------------------------------------------------------------

variable "trail_object_lock_mode" {
  description = <<-EOT
    S3 Object Lock mode for the log bucket. GOVERNANCE can be undone by an
    administrator with a specific permission; COMPLIANCE cannot be undone by
    anyone, including the root user, until each object's retention passes.
    COMPLIANCE is the setting for an account with known adversaries. See
    modules/cloudtrail/variables.tf.
  EOT
  type        = string
  default     = "GOVERNANCE"
}

variable "trail_object_lock_days" {
  description = "Per-object lock retention for log files, in days."
  type        = number
  default     = 365
}

variable "trail_s3_data_event_bucket_arns" {
  description = "Buckets whose object-level access is also recorded. The Terraform state bucket belongs here: its contents are a map of the environment."
  type        = list(string)
  default     = []
}

variable "enable_network_change_alarms" {
  description = "Also alarm on security group, route table, NACL, gateway and VPC changes. Noisy in an account where Terraform applies daily."
  type        = bool
  default     = false
}

variable "unauthorized_calls_threshold" {
  description = "AccessDenied responses in five minutes that count as probing rather than noise."
  type        = number
  default     = 10
}

# --- Detection -------------------------------------------------------------

variable "enable_guardduty" {
  description = "Create the GuardDuty detector."
  type        = bool
  default     = true
}

variable "enable_guardduty_runtime_monitoring" {
  description = "GuardDuty Runtime Monitoring with the managed Fargate agent, which sees inside the containers. Billed per vCPU-hour of monitored tasks."
  type        = bool
  default     = true
}

variable "guardduty_min_alert_severity" {
  description = "Lowest GuardDuty severity that reaches the topic. 4 is Medium."
  type        = number
  default     = 4
}

variable "enable_config" {
  description = "Run the AWS Config recorder and the managed rule set. Security Hub's controls depend on it."
  type        = bool
  default     = false
}

variable "enable_security_hub" {
  description = "Enable Security Hub with the Foundational and CIS standards. Requires enable_config."
  type        = bool
  default     = true

  validation {
    condition     = !var.enable_security_hub || var.enable_config
    error_message = "enable_security_hub needs enable_config: most Security Hub controls are Config rules underneath."
  }
}

variable "enable_access_analyzer" {
  description = "Create an account-level IAM Access Analyzer."
  type        = bool
  default     = true
}

# --- Key -------------------------------------------------------------------

variable "kms_administrator_arns" {
  description = "Principals that administer the security key. Empty gives administration to the account root. Same semantics as the workload key."
  type        = list(string)
  default     = []
}

variable "log_retention_days" {
  description = "Retention for the CloudWatch copy of the trail."
  type        = number
  default     = 400
}

variable "tags" {
  description = "Extra tags applied to everything in this stack."
  type        = map(string)
  default     = {}
}

# --- Who administers the protected resources --------------------------------

variable "administrator_permission_sets" {
  description = <<-EOT
    Identity Center permission sets whose roles run Terraform here. The trail
    bucket's policy lets only these change its default retention; everyone
    else in the account is denied by the bucket itself. Same names as the
    workload's kms_operator_permission_sets; the provisioned role's path and
    suffix are matched by pattern.
  EOT
  type        = list(string)
  default     = ["UrbaniQA-Admin", "AdministratorAccess"]
}

variable "administrator_principal_arns" {
  description = "Further administrator role ARNs or ArnLike patterns outside Identity Center. Rarely needed."
  type        = list(string)
  default     = []
}
