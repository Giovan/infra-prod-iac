# ---------------------------------------------------------------------------
# One provider, in Identity Center's home region
#
# Identity Center is enabled once per organization, in one region, and its
# APIs answer only there. Urbani's lives in us-east-2. That has no bearing on
# where the workload runs: a permission set provisions an IAM role into the
# account, IAM is global, and the role works in us-east-2 like any other. The
# only place the two regions meet is a developer's ~/.aws/config, where
# sso_region is this one and region is the workload's — see the cli_config
# output.
# ---------------------------------------------------------------------------

provider "aws" {
  region = var.identity_center_region

  default_tags {
    tags = local.common_tags
  }
}

data "aws_caller_identity" "current" {}
data "aws_organizations_organization" "this" {}

# Permission sets and assignments are administered from the management
# account, or from the one account registered as Identity Center's delegated
# administrator. From anywhere else every resource here fails, so say so once,
# before the plan.
resource "terraform_data" "administration_guard" {
  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.current.account_id == local.administration_account_id
      error_message = "Credentials resolve to ${data.aws_caller_identity.current.account_id}, but Identity Center is administered from ${local.administration_account_id}. Use management-account credentials, or set delegated_administrator_account_id if administration was delegated."
    }
  }
}
