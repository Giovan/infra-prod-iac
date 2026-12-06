variable "name" {
  description = "Name prefix for every resource in this module."
  type        = string
}

variable "region" {
  description = "Region the VPC lives in. Passed in explicitly so the module never needs a provider-region lookup."
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC. Must be large enough to carve three tiers of subnets out of it."
  type        = string

  validation {
    condition     = can(cidrnetmask(var.vpc_cidr)) && tonumber(split("/", var.vpc_cidr)[1]) <= 20
    error_message = "vpc_cidr must be a valid CIDR of /20 or larger (smaller prefix length)."
  }
}

variable "az_count" {
  description = "How many availability zones to spread the three subnet tiers across."
  type        = number
  default     = 3

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 4
    error_message = "az_count must be between 2 and 4."
  }
}

variable "subnet_newbits" {
  description = "Bits added to the VPC prefix length when carving subnets. 8 turns a /16 into /24s."
  type        = number
  default     = 8
}

variable "single_nat_gateway" {
  description = "Run one shared NAT gateway instead of one per AZ. Cheaper, but the NAT becomes a zonal SPOF."
  type        = bool
  default     = false
}

variable "enable_flow_logs" {
  description = "Ship VPC flow logs to CloudWatch Logs."
  type        = bool
  default     = true
}

variable "flow_logs_retention_days" {
  description = "Retention for the VPC flow log group."
  type        = number
  default     = 90
}

variable "flow_logs_traffic_type" {
  description = "Which flows to capture: ALL, ACCEPT, or REJECT. REJECT drops the bulk of records (accepted traffic) and is the biggest flow-log ingestion saver; ALL is the fullest picture."
  type        = string
  default     = "ALL"
  validation {
    condition     = contains(["ALL", "ACCEPT", "REJECT"], var.flow_logs_traffic_type)
    error_message = "flow_logs_traffic_type must be ALL, ACCEPT, or REJECT."
  }
}

variable "flow_logs_max_aggregation_interval" {
  description = "Flow-log aggregation window in seconds: 60 (finest, most records/cost) or 600 (10x fewer records)."
  type        = number
  default     = 60
  validation {
    condition     = contains([60, 600], var.flow_logs_max_aggregation_interval)
    error_message = "flow_logs_max_aggregation_interval must be 60 or 600."
  }
}

variable "enable_interface_endpoints" {
  description = <<-EOT
    Create interface VPC endpoints for AWS APIs. Keeps ECR pulls, log shipping and
    Session Manager traffic off the NAT gateway and off the public internet.
    Each endpoint bills per AZ per hour, so it can be turned off for throwaway environments.
  EOT
  type        = bool
  default     = true
}

variable "interface_endpoint_services" {
  description = "Short service names to create interface endpoints for."
  type        = list(string)
  default = [
    "ecr.api",
    "ecr.dkr",
    "logs",
    "secretsmanager",
    "ssm",
    "ssmmessages",
    "ec2messages",
  ]
}

variable "interface_endpoint_policies" {
  description = <<-EOT
    Endpoint policies, keyed by the same short service name as
    interface_endpoint_services. A service with no entry keeps the AWS default
    policy, which allows every action by every principal on every resource.

    The policy belongs to the caller rather than this module because it is the
    account perimeter being expressed, and the account id lives in the stack.
  EOT
  type        = map(string)
  default     = {}
}

variable "kms_key_arn" {
  description = "KMS key used to encrypt the flow log group. Null falls back to the CloudWatch Logs default key."
  type        = string
  default     = null
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}
