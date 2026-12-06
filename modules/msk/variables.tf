variable "name" {
  description = "Name prefix for the cluster, its configuration and its log group."
  type        = string
}

variable "vpc_id" {
  description = "VPC the broker security group is created in."
  type        = string
}

variable "subnet_ids" {
  description = <<-EOT
    Isolated data subnets for the brokers, one per AZ. MSK requires either two
    or three, and the broker count must be a whole multiple of how many are
    given here.
  EOT
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) == 2 || length(var.subnet_ids) == 3
    error_message = "MSK requires exactly 2 or 3 client subnets, each in a different AZ."
  }
}

variable "kafka_version" {
  description = "Kafka version the brokers run."
  type        = string
  default     = "3.6.0"
}

variable "broker_instance_type" {
  description = <<-EOT
    Broker size. kafka.t3.small is the cheapest MSK broker and is fine for
    development and light production traffic; it is burstable, so sustained
    throughput will exhaust its CPU credits. Move to kafka.m7g.large when
    that starts happening.
  EOT
  type        = string
  default     = "kafka.t3.small"
}

variable "brokers_per_az" {
  description = "Brokers in each AZ. The cluster ends up with brokers_per_az multiplied by the subnet count."
  type        = number
  default     = 1

  validation {
    condition     = var.brokers_per_az >= 1
    error_message = "brokers_per_az must be at least 1."
  }
}

variable "broker_volume_size" {
  description = "EBS storage per broker, in GiB. This is the main knob on retained log size."
  type        = number
  default     = 100
}

variable "kms_key_arn" {
  description = "KMS key for at-rest encryption of the broker volumes."
  type        = string
  default     = null
}

variable "enhanced_monitoring" {
  description = "DEFAULT, PER_BROKER, PER_TOPIC_PER_BROKER or PER_TOPIC_PER_PARTITION. Finer levels cost more in CloudWatch metrics."
  type        = string
  default     = "PER_BROKER"
}

variable "num_partitions" {
  description = "Default partition count for auto-created topics. Partitions are the unit of consumer parallelism."
  type        = number
  default     = 6
}

variable "log_retention_hours" {
  description = "Default Kafka topic retention."
  type        = number
  default     = 168
}

variable "cloudwatch_log_retention_days" {
  description = "Retention for the broker log group."
  type        = number
  default     = 30
}

variable "enable_open_monitoring" {
  description = "Expose JMX and node Prometheus endpoints for scraping."
  type        = bool
  default     = true
}

variable "extra_server_properties" {
  description = "Additional Kafka server properties merged over the defaults, as key => value."
  type        = map(string)
  default     = {}
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}
