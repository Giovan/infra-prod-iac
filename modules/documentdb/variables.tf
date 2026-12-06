variable "name" {
  description = "Name prefix for the cluster, its instances and its security group."
  type        = string
}

variable "vpc_id" {
  description = "VPC the security group is created in."
  type        = string
}

variable "subnet_ids" {
  description = "Isolated data-tier subnets. These have no default route, so the cluster has no internet path either way."
  type        = list(string)
}

variable "engine_version" {
  description = "DocumentDB engine version. 5.0 is the current major and is wire-compatible with MongoDB 5.0."
  type        = string
  default     = "5.0.0"
}

variable "master_username" {
  description = "Master user. The password is generated and rotated by AWS, never set here."
  type        = string
  default     = "docdbadmin"
}

variable "port" {
  description = "Port the cluster listens on. 27017 is the MongoDB default, so clients need no special configuration."
  type        = number
  default     = 27017
}

# --- Capacity --------------------------------------------------------------

variable "instance_class" {
  description = <<-EOT
    Instance class for every member of the cluster.

    "db.serverless" switches the cluster to Serverless v2, billed per capacity
    unit-hour between serverless_min_capacity and serverless_max_capacity. That
    suits an environment that idles, because an idle cluster falls back to the
    floor instead of paying for a provisioned instance around the clock.

    "db.t4g.medium" is the cheapest provisioned class and the right choice once
    load is steady enough that a fixed instance is cheaper than a variable one.
  EOT
  type        = string
  default     = "db.t4g.medium"
}

variable "instance_count" {
  description = <<-EOT
    Instances in the cluster. One is a single point of failure and fine for
    development; two or more put replicas in other AZs and give the cluster
    something to fail over to. The first is the writer, the rest are readers.
  EOT
  type        = number
  default     = 2

  validation {
    condition     = var.instance_count >= 1 && var.instance_count <= 16
    error_message = "instance_count must be between 1 and 16."
  }
}

variable "serverless_min_capacity" {
  description = "Minimum DocumentDB capacity units when instance_class is db.serverless. 0.5 is the floor AWS allows."
  type        = number
  default     = 0.5
}

variable "serverless_max_capacity" {
  description = "Maximum capacity units when instance_class is db.serverless. This is the cost ceiling, so set it deliberately."
  type        = number
  default     = 4
}

# --- Durability ------------------------------------------------------------

variable "kms_key_arn" {
  description = "KMS key for storage encryption. Null falls back to the AWS-managed DocumentDB key."
  type        = string
  default     = null
}

variable "backup_retention_period" {
  description = "Days of automated backups."
  type        = number
  default     = 14
}

variable "preferred_backup_window" {
  description = "Daily backup window, UTC."
  type        = string
  default     = "03:00-04:00"
}

variable "preferred_maintenance_window" {
  description = "Weekly maintenance window, UTC."
  type        = string
  default     = "sun:04:30-sun:05:30"
}

variable "deletion_protection" {
  description = "Refuse to delete the cluster through the API."
  type        = bool
  default     = true
}

variable "skip_final_snapshot" {
  description = "Skip the final snapshot on destroy. True only for throwaway environments."
  type        = bool
  default     = false
}

variable "apply_immediately" {
  description = "Apply changes at once rather than in the maintenance window."
  type        = bool
  default     = false
}

# --- Observability ---------------------------------------------------------

variable "enabled_cloudwatch_logs_exports" {
  description = <<-EOT
    Log types shipped to CloudWatch. "audit" records connection and command
    activity and needs audit_logs enabled in the parameter group, which this
    module does. "profiler" records slow operations and needs the profiler
    parameters below.
  EOT
  type        = list(string)
  default     = ["audit", "profiler"]
}

variable "profiler_threshold_ms" {
  description = "Operations slower than this are written to the profiler log."
  type        = number
  default     = 500
}

variable "performance_insights_enabled" {
  description = "Enable Performance Insights on each instance. Not offered on db.serverless."
  type        = bool
  default     = true
}

variable "extra_parameters" {
  description = "Additional cluster parameter group entries, as name => value."
  type        = map(string)
  default     = {}
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}
