variable "region" {
  description = "Region the state bucket lives in. Every other stack points its backend here."
  type        = string
  default     = "us-east-2"
}

variable "name_prefix" {
  description = "Prefix for the generated bucket name."
  type        = string
  default     = "urbaniqa"
}

variable "account_id" {
  description = "Account this bucket belongs in. When set, the plan refuses credentials that resolve anywhere else — the same guard the other stacks have, here to keep a state bucket named after one account from being created in another."
  type        = string
  default     = null

  validation {
    condition     = var.account_id == null || can(regex("^[0-9]{12}$", var.account_id))
    error_message = "account_id must be a 12 digit AWS account id."
  }
}

variable "bucket_name" {
  description = "Explicit bucket name. Null derives one from name_prefix and the account id."
  type        = string
  default     = null
}

variable "noncurrent_version_retention_days" {
  description = "How long superseded state versions are kept before expiry."
  type        = number
  default     = 90
}

variable "tags" {
  description = "Extra tags applied to everything in this stack."
  type        = map(string)
  default     = {}
}
