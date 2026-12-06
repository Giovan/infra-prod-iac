variable "name" {
  description = "Name prefix for the trail, its bucket, log group and alarms."
  type        = string
}

variable "region" {
  description = "Home region. The trail is multi-region; this is where its log group and alarms live."
  type        = string
}

variable "account_id" {
  description = "Account the trail records. Used in the bucket policy, the trail ARN and the key conditions."
  type        = string
}

variable "kms_key_arn" {
  description = "Key encrypting the log files and the log group. Its policy must allow cloudtrail.amazonaws.com to generate data keys — see the calling stack's kms.tf."
  type        = string
}

variable "alert_topic_arn" {
  description = "Topic the CloudTrail-derived alarms publish to."
  type        = string
  default     = null
}

variable "log_retention_days" {
  description = "How long the CloudWatch copy of the trail is kept. This copy exists for alarming; the S3 copy is the record."
  type        = number
  default     = 400
}

variable "s3_retention_days" {
  description = "How long log files stay in S3 before expiring. Cannot be shorter than the object lock retention."
  type        = number
  default     = 730
}

variable "object_lock_mode" {
  description = <<-EOT
    S3 Object Lock retention mode for the log bucket, or null for none.

    GOVERNANCE: objects cannot be deleted or overwritten for the retention
    period by anyone without the s3:BypassGovernanceRetention permission,
    which no role here has. An administrator can still clean up deliberately.

    COMPLIANCE: nobody can, including the account root, until the period ends.
    This is the setting for an account with adversaries: an attacker who gains
    administrator access cannot erase the record of how they got in. It also
    means the bucket cannot be destroyed until every object has aged out.
  EOT
  type        = string
  default     = "GOVERNANCE"

  validation {
    condition     = var.object_lock_mode == null || contains(["GOVERNANCE", "COMPLIANCE"], var.object_lock_mode)
    error_message = "object_lock_mode must be GOVERNANCE, COMPLIANCE or null."
  }
}

variable "object_lock_days" {
  description = "Object Lock retention period per log file, in days."
  type        = number
  default     = 365
}

variable "deny_bucket_deletion" {
  description = <<-EOT
    Add bucket-policy statements denying s3:DeleteBucket and
    s3:DeleteBucketPolicy to every principal, and s3:PutBucketObjectLockConfiguration
    to everyone but lock_administrator_arn_patterns. Object Lock protects the
    objects; this protects the bucket around them. Destroying the stack later
    means removing these statements first, on purpose, in a plan somebody reads.
  EOT
  type        = bool
  default     = true
}

variable "s3_data_event_bucket_arns" {
  description = <<-EOT
    Buckets whose object-level reads and writes are also recorded. Management
    events are always on; data events cost extra and are worth it for exactly
    one kind of bucket here — the Terraform state bucket, whose contents are a
    map of the environment. Pass bucket ARNs without a trailing slash.
  EOT
  type        = list(string)
  default     = []
}

variable "enable_network_change_alarms" {
  description = <<-EOT
    Also alarm on security group, network ACL, route table, gateway and VPC
    changes. CIS asks for these; in an account where Terraform applies several
    times a day they fire on every apply and get muted within a week. Off by
    default — turn them on in an account that changes rarely.
  EOT
  type        = bool
  default     = false
}

variable "unauthorized_calls_threshold" {
  description = <<-EOT
    AccessDenied and UnauthorizedOperation responses in five minutes before the
    alarm fires. CIS says one. Normal operation produces a trickle — a plan
    probing for an optional resource, a console page loading a widget the user
    cannot see — so the default is high enough to mean a pattern rather than a
    single event.
  EOT
  type        = number
  default     = 10
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}

variable "lock_administrator_arn_patterns" {
  description = <<-EOT
    Role ARNs, or ArnLike patterns, that may change the bucket's default
    retention — in practice the roles that run Terraform, for example
    arn:aws:iam::<account>:role/aws-reserved/sso.amazonaws.com/*AWSReservedSSO_UrbaniQA-Admin_*.
    Everyone else is denied by the bucket policy. Empty means the deny is not
    written at all: a deny with no exception would also stop this
    configuration from setting the retention in the first place.
  EOT
  type        = list(string)
  default     = []
}
