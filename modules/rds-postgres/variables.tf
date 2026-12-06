variable "name" {
  description = "Name prefix. Instance identifiers become <name>-<key>."
  type        = string
}

variable "vpc_id" {
  description = "VPC the shared database security group is created in."
  type        = string
}

variable "subnet_ids" {
  description = "Isolated data subnets. These must have no route to an internet or NAT gateway."
  type        = list(string)
}

variable "databases" {
  description = <<-EOT
    The Postgres instances to create, keyed by a short logical name.
    Every key becomes an instance identifier, a database name and a
    Secrets Manager secret holding its own rotating master credentials.
  EOT
  type = map(object({
    db_name               = string
    master_username       = optional(string, "postgres")
    instance_class        = optional(string, "db.t4g.medium")
    allocated_storage     = optional(number, 50)
    max_allocated_storage = optional(number, 200)
    multi_az              = optional(bool, true)

    # Per-instance overrides for settings that were module-wide and should not
    # have been: they depend on the instance class. Performance Insights is not
    # available on db.t4g.micro/small at all, so one flag for every instance
    # forced the smallest instance's answer onto the largest. Null means "use
    # the module-level default", which is what every instance did before.
    backup_window                = optional(string)
    maintenance_window           = optional(string)
    monitoring_interval          = optional(number)
    performance_insights_enabled = optional(bool)

    # The KMS key Performance Insights writes under. RDS will NOT change this
    # on an existing instance — ModifyDBInstance answers "You can't change your
    # Performance Insights KMS key" — so it is recorded per instance rather
    # than derived. An instance where PI was switched on in the console holds
    # the aws/rds managed key, and the only way to the workload CMK is to
    # disable PI, apply, then re-enable it with the key you want.
    performance_insights_kms_key_id = optional(string)
  }))

  # Empty is valid: a stack that uses Aurora instead passes no standalone
  # instances. The module still creates the shared subnet group and security
  # group, which cost nothing and keep references stable.
}

variable "engine_version" {
  description = "Postgres version. A bare major version lets AWS pick the current minor."
  type        = string
  default     = "16"
}

variable "port" {
  description = "Postgres listener port."
  type        = number
  default     = 5432
}

variable "kms_key_arn" {
  description = "KMS key for storage, Performance Insights and the master password secret."
  type        = string
  default     = null
}

variable "backup_retention_period" {
  description = "Days of automated backups to keep."
  type        = number
  default     = 14
}

variable "backup_window" {
  description = "Daily UTC window for automated backups."
  type        = string
  default     = "03:00-04:00"
}

variable "maintenance_window" {
  description = "Weekly UTC window for patching."
  type        = string
  default     = "sun:04:30-sun:05:30"
}

variable "monitoring_interval" {
  description = "Enhanced monitoring granularity in seconds. 0 disables it."
  type        = number
  default     = 60
}

variable "performance_insights_enabled" {
  description = <<-EOT
    Enable Performance Insights. Turn this off when using the smallest burstable
    classes (db.t4g.micro, db.t4g.small and their t3 equivalents), which do not
    support it and will fail the create call.
  EOT
  type        = bool
  default     = true
}

variable "performance_insights_retention_period" {
  description = "Days of Performance Insights history. 7 is the free tier."
  type        = number
  default     = 7
}

variable "deletion_protection" {
  description = "Refuse to delete the instances through the API."
  type        = bool
  default     = true
}

variable "skip_final_snapshot" {
  description = "Skip the final snapshot on destroy. Leave false outside throwaway environments."
  type        = bool
  default     = false
}

variable "apply_immediately" {
  description = "Apply modifications at once instead of during the maintenance window."
  type        = bool
  default     = false
}

variable "ca_cert_identifier" {
  description = "RDS CA bundle, for example rds-ca-rsa2048-g1. Null keeps the account default."
  type        = string
  default     = null
}

variable "extra_parameters" {
  description = "Additional Postgres parameters merged over the hardened defaults."
  type = map(object({
    value        = string
    apply_method = optional(string, "immediate")
  }))
  default = {}
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}
