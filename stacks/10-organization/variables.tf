variable "region" {
  description = "Region the provider talks to. Organizations is a global service, but the provider still needs one."
  type        = string
  default     = "us-east-2"
}

variable "organizational_units" {
  description = "Organizational units created directly under the root, keyed by a short slug."
  type        = map(object({ name = string }))

  default = {
    infra       = { name = "Infra" }
    development = { name = "Development" }
  }
}

variable "accounts" {
  description = <<-EOT
    Member accounts to create, keyed by a short slug. `ou` must match a key in
    organizational_units. Every email address must be globally unique across all
    of AWS and must be a mailbox you actually control, since it becomes the
    account's root user. Plus-addressing (team+infra@example.com) works well.
  EOT
  type = map(object({
    name  = string
    email = string
    ou    = string
  }))

  validation {
    condition     = alltrue([for a in var.accounts : can(regex("^[^@]+@[^@]+\\.[^@]+$", a.email))])
    error_message = "Every account needs a valid, unique email address."
  }
}

variable "account_access_role_name" {
  description = <<-EOT
    Role Organizations creates in each new member account, assumable from the
    management account. The workload stack assumes this role to build each VPC.
  EOT
  type        = string
  default     = "OrganizationAccountAccessRole"
}

variable "aws_service_access_principals" {
  description = "Org-wide services allowed to operate across member accounts."
  type        = list(string)

  default = [
    "cloudtrail.amazonaws.com",
    "config.amazonaws.com",
    "guardduty.amazonaws.com",
    "securityhub.amazonaws.com",
    "sso.amazonaws.com",
    "ram.amazonaws.com",
    "account.amazonaws.com",
  ]
}

variable "enable_service_control_policies" {
  description = "Attach the baseline guardrail SCPs. Requires feature_set ALL."
  type        = bool
  default     = true
}

variable "allowed_regions" {
  description = "Regions member accounts may create resources in. Global services stay exempt."
  type        = list(string)
  default     = ["us-east-2", "us-west-2"]
}

variable "tags" {
  description = "Extra tags applied to everything in this stack."
  type        = map(string)
  default     = {}
}
