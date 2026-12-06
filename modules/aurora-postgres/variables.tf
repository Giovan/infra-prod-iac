variable "name" {
  description = "Name prefix. The cluster becomes <name>-aurora; instances become <name>-<key>."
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

variable "database_name" {
  description = "Name of the default database created in the cluster."
  type        = string
}

variable "master_username" {
  description = "Master username."
  type        = string
  default     = "postgres"
}

variable "instances" {
  description = <<-EOT
    Aurora cluster instances, keyed by a short logical name. The first instance
    Aurora creates becomes the writer; for failover behaviour the promotion_tier
    matters: tier 0 is promoted first, so it should be the largest instance.
  EOT
  type = map(object({
    instance_class    = string
    availability_zone = optional(string)
    promotion_tier    = optional(number, 1)

    monitoring_interval          = optional(number)
    performance_insights_enabled = optional(bool)

    # The KMS key Performance Insights writes under. RDS will NOT change this
    # on an existing instance, so it is recorded per instance. Null falls back
    # to the module-level kms_key_arn.
    performance_insights_kms_key_id = optional(string)
  }))

  validation {
    condition     = length(var.instances) > 0
    error_message = "At least one instance must be defined."
  }
}

variable "engine_version" {
  description = "Aurora PostgreSQL version. A bare major version lets AWS pick the current minor."
  type        = string
  default     = "16"
}

variable "port" {
  description = "Postgres listener port."
  type        = number
  default     = 5432
}

variable "storage_type" {
  description = "Aurora storage type: aurora (standard) or aurora-iopt1 (I/O optimised, no per-IO charges)."
  type        = string
  default     = "aurora-iopt1"

  validation {
    condition     = contains(["aurora", "aurora-iopt1"], var.storage_type)
    error_message = "storage_type must be aurora or aurora-iopt1."
  }
}

variable "kms_key_arn" {
  description = "KMS key for storage, Performance Insights and the master password secret."
  type        = string
  default     = null
}

variable "backup_retention_period" {
  description = "Days of automated backups to keep (1-35 for Aurora)."
  type        = number
  default     = 7
}

variable "backup_window" {
  description = "Daily UTC window for automated backups."
  type        = string
  default     = "08:00-09:00"
}

variable "maintenance_window" {
  description = "Weekly UTC window for patching."
  type        = string
  default     = "sun:09:00-sun:10:00"
}

variable "monitoring_interval" {
  description = "Enhanced monitoring granularity in seconds. 0 disables it."
  type        = number
  default     = 60
}

variable "performance_insights_enabled" {
  description = <<-EOT
    Enable Performance Insights. Turn this off when using the smallest burstable
    classes (db.t4g.micro, db.t4g.small), which do not support it.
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
  description = "Refuse to delete the cluster through the API."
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
  description = "RDS CA bundle for the instances. Null keeps the account default."
  type        = string
  default     = "rds-ca-rsa2048-g1"
}

variable "extra_cluster_parameters" {
  description = <<-EOT
    Additional Aurora cluster parameter group settings merged over the hardened
    defaults. Use this for DMS/CDC parameters like rds.logical_replication.
  EOT
  type = map(object({
    value        = string
    apply_method = optional(string, "immediate")
  }))
  default = {}
}

variable "extra_instance_parameters" {
  description = "Additional instance parameter group settings merged over the hardened defaults."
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
