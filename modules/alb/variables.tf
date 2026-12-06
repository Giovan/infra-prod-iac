variable "name" {
  description = "Name prefix. ALB and target group names are truncated to the 32 character AWS limit."
  type        = string
}

variable "vpc_id" {
  description = "VPC the target group is registered in."
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR. The load balancer is only allowed to egress to this range, on the target port."
  type        = string
}

variable "subnet_ids" {
  description = "Public subnets the load balancer nodes are placed in."
  type        = list(string)
}

variable "internal" {
  description = "Make the load balancer internal instead of internet-facing."
  type        = bool
  default     = false
}

variable "ingress_cidrs" {
  description = "Client CIDRs allowed to reach the listener."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "target_port" {
  description = "Port the ECS tasks listen on."
  type        = number
  default     = 8080
}

variable "additional_target_ports" {
  description = <<-EOT
    Further ports the load balancer may forward to inside the VPC, for services
    attached by other stacks (see stacks/30-app).

    This lives here rather than in the app stacks on purpose. A security group
    rule is identified by protocol, port and source, so two app stacks both
    adding "egress to the VPC on 8080" would be the same rule twice and the
    second apply would fail on a duplicate. One owner, declared once, avoids
    a race that only shows up when the second app is created.
  EOT
  type        = list(number)
  default     = []
}

variable "health_check_path" {
  description = "HTTP path the target group probes."
  type        = string
  default     = "/"
}

variable "health_check_matcher" {
  description = "HTTP status codes counted as healthy."
  type        = string
  default     = "200-399"
}

variable "enable_https" {
  description = <<-EOT
    Whether to build the HTTPS listener and the port 80 redirect. Null, the
    default, derives it from certificate_arn being set — which is fine when
    the ARN is known at plan time, and fails with "Invalid count argument"
    when the certificate is created in the same apply. A caller that knows
    the answer from its own variables passes it here instead.
  EOT
  type        = bool
  default     = null
}

variable "certificate_arn" {
  description = <<-EOT
    ACM certificate for the HTTPS listener. When set, port 80 permanently redirects
    to 443 and all traffic is terminated on TLS 1.2+. When null the module serves
    plain HTTP on port 80, which is only appropriate for a throwaway environment.
  EOT
  type        = string
  default     = null
}

variable "ssl_policy" {
  description = "Predefined ELB security policy for the HTTPS listener."
  type        = string
  default     = "ELBSecurityPolicy-TLS13-1-2-2021-06"
}

variable "enable_deletion_protection" {
  description = "Refuse to delete the load balancer through the API."
  type        = bool
  default     = false
}

variable "idle_timeout" {
  description = "Seconds an idle connection is kept open."
  type        = number
  default     = 60
}

variable "deregistration_delay" {
  description = "Seconds the target group waits for in-flight requests before removing a task."
  type        = number
  default     = 30
}

variable "access_logs_bucket" {
  description = "S3 bucket for ALB access logs. Null disables access logging."
  type        = string
  default     = null
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}
