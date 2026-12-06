variable "name" {
  description = "Name prefix for the analyzer and the EventBridge rule."
  type        = string
}

variable "alert_topic_arn" {
  description = "Topic notified of new Access Analyzer findings. Null leaves them in the console."
  type        = string
  default     = null
}

variable "enable_alerts" {
  description = <<-EOT
    Create the EventBridge rule and target that publish to alert_topic_arn.
    A separate switch rather than "alert_topic_arn != null" on purpose: the
    topic is normally created in the same apply, so its ARN is not known when
    the plan decides how many resources exist, and count cannot depend on it.
    Set false only when there is genuinely no topic to publish to.
  EOT
  type        = bool
  default     = true
}

variable "account_alias" {
  description = "Human-readable sign-in alias for the account, or null to leave it unset. One per account."
  type        = string
  default     = null
}

variable "require_imdsv2_by_default" {
  description = "Make IMDSv2 the account-wide default for new instances, so a launch that forgets to ask for it gets it anyway."
  type        = bool
  default     = true
}

variable "enable_access_analyzer" {
  description = "Create an account-level IAM Access Analyzer, which finds resources — buckets, keys, roles, secrets — that a principal outside the account can reach."
  type        = bool
  default     = true
}

variable "password_minimum_length" {
  description = "Minimum IAM user password length. Applies to IAM users only, of which there should be none; the policy exists so a stray one is at least not weak."
  type        = number
  default     = 16
}

variable "password_max_age_days" {
  description = "IAM user password expiry."
  type        = number
  default     = 90
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}
