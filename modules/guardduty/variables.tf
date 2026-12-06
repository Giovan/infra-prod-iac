variable "name" {
  description = "Name prefix for the EventBridge rule and target."
  type        = string
}

variable "alert_topic_arn" {
  description = "Topic that receives findings at or above min_alert_severity. Null creates the detector with no notification path."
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

variable "finding_publishing_frequency" {
  description = "How often GuardDuty exports updated findings to EventBridge. FIFTEEN_MINUTES is the fastest."
  type        = string
  default     = "FIFTEEN_MINUTES"
}

variable "min_alert_severity" {
  description = <<-EOT
    Lowest GuardDuty severity that pages. GuardDuty scores 0.1–8.9: Low is
    below 4, Medium 4–6.9, High 7–8.9. Four pages on Medium and up, which is
    the usual choice; every finding is still in the console and in Security
    Hub whether or not it paged.
  EOT
  type        = number
  default     = 4
}

variable "enable_s3_protection" {
  description = "Analyse S3 data events for exfiltration and unusual access. Cheap, and the state bucket alone justifies it."
  type        = bool
  default     = true
}

variable "enable_malware_protection" {
  description = "Scan EBS volumes attached to instances that raise a finding. Billed per GB scanned, only when a finding triggers it."
  type        = bool
  default     = true
}

variable "enable_rds_protection" {
  description = "Analyse RDS login activity for credential stuffing and anomalous access."
  type        = bool
  default     = true
}

variable "enable_runtime_monitoring" {
  description = <<-EOT
    Runtime Monitoring with the Fargate agent managed by GuardDuty: sees
    process, network and file activity inside the containers themselves, not
    only the account's API calls. This is what notices a reverse shell or a
    crypto miner that the CloudTrail-based detections cannot. Billed per vCPU
    per hour of monitored tasks.
  EOT
  type        = bool
  default     = true
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}
