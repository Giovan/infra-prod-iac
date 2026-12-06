variable "name" {
  description = "Name prefix for all honeypot resources."
  type        = string
}

variable "tags" {
  description = "Tags applied to every resource."
  type        = map(string)
  default     = {}
}

# --- WAF / ALB tarpit --------------------------------------------------------

variable "alb_arns" {
  description = "ARNs of the ALBs to attach the honeypot WAF ACL to."
  type        = list(string)
  default     = []
}

variable "honeypot_path_patterns" {
  description = "Regex patterns matching URI paths to trap. Tested against the lowercase request URI."
  type        = list(string)
  default = [
    "^/(?:wp-admin|wp-login\\.php|wp-content|wordpress|xmlrpc\\.php)",
    "^/\\.(?:env|git|aws|htpasswd|htaccess)",
    "^/(?:phpmyadmin|pma|adminer)",
    "^/(?:actuator|solr|jenkins|debug|telescope)",
    "^/(?:server-status|server-info|api/v1/pods|elmah\\.axd)",
    "^/(?:config\\.json|backup\\.sql|dump\\.sql|web\\.config)",
  ]

  validation {
    condition     = length(var.honeypot_path_patterns) <= 10
    error_message = "WAFv2 regex pattern sets accept at most 10 patterns."
  }
}

variable "waf_alarm_threshold" {
  description = "Blocked honeypot requests per 5-minute period that trigger the WAF alarm. Tune up in noisy environments."
  type        = number
  default     = 50
}

# --- VPC canary --------------------------------------------------------------

variable "vpc_id" {
  description = "VPC ID for the canary instance."
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR block. The canary accepts all TCP from this range so any internal scan triggers an alarm."
  type        = string
}

variable "subnet_id" {
  description = "Private subnet for the canary instance."
  type        = string
}

variable "ami_ssm_parameter" {
  description = "SSM parameter for the canary AMI."
  type        = string
  default     = "/aws/service/ami-amazon-linux-latest/al2023-ami-minimal-kernel-default-arm64"
}

# --- Encryption and alerting -------------------------------------------------

variable "kms_key_arn" {
  description = "KMS key ARN for encrypting the canary secret and WAF log group."
  type        = string
  default     = null
}

variable "sns_topic_arn" {
  description = "SNS topic ARN where all honeypot alarms fire."
  type        = string
}

variable "log_retention_days" {
  description = "Retention for the WAF log group."
  type        = number
  default     = 30
}
