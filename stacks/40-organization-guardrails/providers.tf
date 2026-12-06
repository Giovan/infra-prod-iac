# ---------------------------------------------------------------------------
# Three accounts, three providers
#
# This stack runs with credentials for the MANAGEMENT account and reaches into
# two member accounts through the role AWS Organizations creates in every
# account it makes (OrganizationAccountAccessRole by default):
#
#   management    creates the organization trail, delegates administration,
#                 attaches service control policies
#   log archive   owns the bucket and key the organization trail writes to
#   audit         becomes the delegated administrator for GuardDuty, Security
#                 Hub and Config, and holds the aggregated view
#
# Neither the bucket nor the security tooling lives in the management account.
# The management account is exempt from every SCP by design, which makes it the
# worst place to keep anything an attacker might want.
# ---------------------------------------------------------------------------

provider "aws" {
  region = var.home_region

  default_tags {
    tags = local.common_tags
  }
}

provider "aws" {
  alias  = "log_archive"
  region = var.home_region

  assume_role {
    role_arn     = "arn:aws:iam::${var.log_archive_account_id}:role/${var.organization_access_role_name}"
    session_name = "terraform-organization-guardrails"
  }

  default_tags {
    tags = local.common_tags
  }
}

provider "aws" {
  alias  = "audit"
  region = var.home_region

  assume_role {
    role_arn     = "arn:aws:iam::${var.audit_account_id}:role/${var.organization_access_role_name}"
    session_name = "terraform-organization-guardrails"
  }

  default_tags {
    tags = local.common_tags
  }
}

data "aws_caller_identity" "management" {}
data "aws_organizations_organization" "this" {}

# Refuses to run anywhere but the management account. Every resource here is
# an organization-level action, and from a member account each would either
# fail with a confusing error or, worse, do something local instead.
resource "terraform_data" "management_guard" {
  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.management.account_id == data.aws_organizations_organization.this.master_account_id
      error_message = "Credentials resolve to ${data.aws_caller_identity.management.account_id}, but the organization's management account is ${data.aws_organizations_organization.this.master_account_id}. This stack must run from the management account."
    }
  }
}
