# --- Where Identity Center is, and where the workload is -------------------

variable "identity_center_region" {
  description = <<-EOT
    Home region of the organization's IAM Identity Center — where it was
    enabled, which is the only region its APIs answer in. Urbani's is
    us-east-2. Unrelated to where the workload runs; see providers.tf.
  EOT
  type        = string
  default     = "us-east-2"
}

variable "workload_region" {
  description = "Region the QA workload runs in. Used for the console relay state and the CLI profile, so a person who signs in lands where the resources are."
  type        = string
  default     = "us-east-2"
}

variable "account_id" {
  description = "The QA account the permission sets are assigned to."
  type        = string
  default     = "701179923456"

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "account_id must be a 12 digit AWS account id."
  }
}

variable "delegated_administrator_account_id" {
  description = "Set only if Identity Center administration has been delegated to a member account and this stack runs from there. Null means the management account."
  type        = string
  default     = null
}

# --- Permission sets -------------------------------------------------------

variable "admin_permission_set_name" {
  description = "Permission set for the people who run Terraform against UrbaniQA. Referenced by name from stacks/20-workload/envs/qa.tfvars (kms_operator_permission_sets)."
  type        = string
  default     = "UrbaniQA-Admin"

  validation {
    condition     = can(regex("^[\\w+=,.@-]{1,32}$", var.admin_permission_set_name))
    error_message = "A permission set name is 1 to 32 characters from [A-Za-z0-9_+=,.@-]."
  }
}

variable "developer_permission_set_name" {
  description = "Permission set for the team: read-only everywhere, plus the developer and bastion operator policies the workload stack creates. Referenced by name from the workload tfvars."
  type        = string
  default     = "UrbaniQA-Developer"

  validation {
    condition     = can(regex("^[\\w+=,.@-]{1,32}$", var.developer_permission_set_name))
    error_message = "A permission set name is 1 to 32 characters from [A-Za-z0-9_+=,.@-]."
  }
}

variable "admin_session_duration" {
  description = "How long an administrator session lasts before signing in again. Four hours covers a full workload apply (MSK and RDS take most of 40 minutes) without lasting a working day."
  type        = string
  default     = "PT4H"

  validation {
    condition     = can(regex("^PT(1[0-2]|[1-9])H$", var.admin_session_duration))
    error_message = "Session duration is ISO 8601, whole hours from PT1H to PT12H."
  }
}

variable "developer_session_duration" {
  description = "How long a developer session lasts. A working day, since nothing it can do is irreversible."
  type        = string
  default     = "PT8H"

  validation {
    condition     = can(regex("^PT(1[0-2]|[1-9])H$", var.developer_session_duration))
    error_message = "Session duration is ISO 8601, whole hours from PT1H to PT12H."
  }
}

variable "admin_managed_policy_arns" {
  description = "AWS managed policies on the admin set. AdministratorAccess: somebody has to create roles, keys and buckets."
  type        = list(string)
  default     = ["arn:aws:iam::aws:policy/AdministratorAccess"]
}

variable "developer_managed_policy_arns" {
  description = "AWS managed policies on the developer set. ViewOnlyAccess rather than ReadOnlyAccess: it lists and describes without reading object contents, so a developer cannot download the state bucket or the trail."
  type        = list(string)
  default     = ["arn:aws:iam::aws:policy/job-function/ViewOnlyAccess"]
}

variable "developer_customer_managed_policy_names" {
  description = <<-EOT
    Policies in the QA account the developer set attaches by name — both
    created by stacks/20-workload: <prefix>-developer (logs, ECS Exec,
    redeploys) and <prefix>-bastion-operator (logged sessions and tunnels).
    They must exist before this stack is applied, or provisioning into the
    account fails on a policy it cannot find.
  EOT
  type        = list(string)
  default     = ["urbaniqa-qa-developer", "urbaniqa-qa-bastion-operator"]
}

# --- Groups ----------------------------------------------------------------

variable "admin_group_name" {
  description = "Identity Center group that receives the admin set."
  type        = string
  default     = "urbaniqa-admins"
}

variable "developer_group_name" {
  description = "Identity Center group that receives the developer set."
  type        = string
  default     = "urbaniqa-developers"
}

variable "create_groups" {
  description = <<-EOT
    Create the two groups in the Identity Center directory. Off by default:
    with an external identity provider (Google Workspace, Entra ID, Okta)
    groups come from the provider through SCIM and are only looked up here.
    Turn on when the identity source is Identity Center's own directory and
    the groups do not exist yet.
  EOT
  type        = bool
  default     = false
}

# --- Cosmetics -------------------------------------------------------------

variable "access_portal_url" {
  description = "The start URL people sign in at — the sso_start_url in ~/.aws/config. Null derives the classic <identity store id>.awsapps.com form; Urbani's instance uses the identitycenter.amazonaws.com/ssoins-… form, so set it."
  type        = string
  default     = null
}

variable "sso_session_name" {
  description = "Name of the [sso-session] block in the printed CLI config. Matching the one people already have avoids a second login for the same instance."
  type        = string
  default     = "urbani-qa-env"
}

variable "tags" {
  description = "Tags on the permission sets."
  type        = map(string)
  default     = {}
}
