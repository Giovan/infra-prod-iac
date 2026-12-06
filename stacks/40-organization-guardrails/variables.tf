variable "home_region" {
  description = "Region the organization trail's bucket, the aggregators and the delegated administrators live in."
  type        = string
  default     = "us-east-2"
}

variable "allowed_regions" {
  description = "Regions member accounts may use. Everything else is denied for regional services, which is how an attacker's preferred quiet region stops being available."
  type        = list(string)
  default     = ["us-east-2"]
}

variable "organization_access_role_name" {
  description = "Role the management account may assume in every member account. Organizations creates OrganizationAccountAccessRole in each account it makes."
  type        = string
  default     = "OrganizationAccountAccessRole"
}

variable "log_archive_account_id" {
  description = "Account that owns the organization trail's bucket. Should hold nothing else, and nobody should have a reason to log in to it."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.log_archive_account_id))
    error_message = "log_archive_account_id must be a 12 digit AWS account id."
  }
}

variable "audit_account_id" {
  description = "Account that becomes delegated administrator for GuardDuty, Security Hub and Config, and where every account's findings aggregate."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.audit_account_id))
    error_message = "audit_account_id must be a 12 digit AWS account id."
  }
}

variable "workload_ou_ids" {
  description = <<-EOT
    Organizational units holding workload accounts — UrbaniQA and anything
    like it. The telemetry-protection, region and workload SCPs attach here.

    Not the Security OU: the audit account has to be able to reconfigure
    GuardDuty and Security Hub, because it administers them for everyone.
  EOT
  type        = list(string)
}

variable "attach_baseline_to_root" {
  description = "Attach the baseline SCP (no leaving the organization, no root user) at the organization root, so it reaches every member account including the security ones."
  type        = bool
  default     = true
}

variable "deny_iam_users_in_workloads" {
  description = <<-EOT
    Deny creating IAM users, access keys and console passwords in workload
    accounts. Humans arrive through roles and CI should use OIDC; a long-lived
    key is the credential most often found in a breach. On by default because
    UrbaniQA is meant to have no IAM users at all.
  EOT
  type        = bool
  default     = true
}

variable "enable_organization_trail" {
  description = "Create the organization trail. Requires trusted access for cloudtrail.amazonaws.com — see README.md in this directory."
  type        = bool
  default     = true
}

variable "trail_object_lock_days" {
  description = "Object Lock (COMPLIANCE) retention for the organization trail's log files, in days."
  type        = number
  default     = 365
}

variable "enable_guardduty_delegation" {
  description = "Make the audit account GuardDuty administrator and auto-enable every current and future member."
  type        = bool
  default     = true
}

variable "enable_security_hub_delegation" {
  description = "Make the audit account Security Hub administrator and auto-enable every member."
  type        = bool
  default     = true
}

variable "enable_config_aggregator" {
  description = "Aggregate every account's Config data into the audit account. Requires trusted access for config.amazonaws.com."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Extra tags applied to everything in this stack."
  type        = map(string)
  default     = {}
}
