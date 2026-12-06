variable "name" {
  description = "Name prefix. The replication group id is truncated to the 40 character AWS limit."
  type        = string
}

variable "vpc_id" {
  description = "VPC the cache security group is created in."
  type        = string
}

variable "subnet_ids" {
  description = "Isolated data subnets to place the cache nodes in."
  type        = list(string)
}

variable "node_type" {
  description = <<-EOT
    Cache node type. cache.t4g.micro is the cheapest usable size and fine for a
    dev account; move to cache.m7g.large or an r7g when the working set stops
    fitting in memory or network throughput becomes the limit.
  EOT
  type        = string
  default     = "cache.t4g.micro"
}

variable "engine_version" {
  description = "Valkey engine version."
  type        = string
  default     = "8.0"
}

variable "parameter_group_family" {
  description = "Parameter group family. Must line up with engine_version."
  type        = string
  default     = "valkey8"
}

variable "num_node_groups" {
  description = <<-EOT
    Shards. One shard holds the whole keyspace; adding shards splits it and is
    how this scales past a single node's memory or CPU. Resharding is online.
  EOT
  type        = number
  default     = 1
}

variable "replicas_per_node_group" {
  description = <<-EOT
    Read replicas per shard. 0 is cheapest and has no failover: losing the node
    loses the shard until it is rebuilt. Use at least 1 in production.
  EOT
  type        = number
  default     = 1
}

variable "multi_az_enabled" {
  description = "Place replicas in other AZs and fail over across them. Requires at least one replica."
  type        = bool
  default     = true
}

variable "port" {
  description = "Cache port."
  type        = number
  default     = 6379
}

variable "enable_iam_auth" {
  description = <<-EOT
    Authenticate clients as IAM principals instead of a shared password. Removes
    the long-lived credential entirely: the app signs a short-lived token with
    its task role. Requires a client library that supports IAM auth and TLS.
  EOT
  type        = bool
  default     = true
}

variable "iam_user_name" {
  description = "Valkey user name clients authenticate as. Must match the IAM auth token's user."
  type        = string
  default     = "appuser"
}

variable "access_string" {
  description = "Valkey ACL rule for the application user. Defaults to full access to every key and channel."
  type        = string
  default     = "on ~* &* +@all"
}

variable "kms_key_arn" {
  description = "KMS key for at-rest encryption."
  type        = string
  default     = null
}

variable "snapshot_retention_limit" {
  description = "Days of automatic snapshots. 0 disables them, which is the cheapest and loses the data on failure."
  type        = number
  default     = 7
}

variable "snapshot_window" {
  description = "Daily UTC window for snapshots."
  type        = string
  default     = "03:00-04:00"
}

variable "maintenance_window" {
  description = "Weekly UTC window for patching."
  type        = string
  default     = "sun:05:00-sun:06:00"
}

variable "auto_minor_version_upgrade" {
  description = "Take minor engine upgrades during the maintenance window."
  type        = bool
  default     = true
}

variable "apply_immediately" {
  description = "Apply modifications at once instead of during the maintenance window."
  type        = bool
  default     = false
}

variable "log_retention_days" {
  description = "Retention for the slow and engine log groups."
  type        = number
  default     = 30
}

variable "parameters" {
  description = "Engine parameters to override."
  type        = map(string)
  default = {
    # Evict the least recently used key rather than erroring once memory fills,
    # which is almost always what a cache should do.
    "maxmemory-policy" = "allkeys-lru"
  }
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}
