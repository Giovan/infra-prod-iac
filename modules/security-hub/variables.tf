variable "name" {
  description = "Name prefix for the EventBridge rule."
  type        = string
}

variable "region" {
  description = "Region, which is part of every standards ARN."
  type        = string
}

variable "alert_topic_arn" {
  description = "Topic that receives new HIGH and CRITICAL findings. Null leaves findings in the console only."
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

variable "enable_foundational_standard" {
  description = "Subscribe to AWS Foundational Security Best Practices, the standard AWS maintains against its own services."
  type        = bool
  default     = true
}

variable "enable_cis_standard" {
  description = "Subscribe to the CIS AWS Foundations Benchmark v3.0.0."
  type        = bool
  default     = true
}

variable "alert_severities" {
  description = "Finding severity labels that page. Everything else stays in the console."
  type        = list(string)
  default     = ["HIGH", "CRITICAL"]
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}
