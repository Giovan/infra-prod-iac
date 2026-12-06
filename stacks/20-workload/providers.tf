# This stack builds one environment into one account.
#
# Two ways to point it at an account, and the difference is only how the
# credentials are obtained:
#
#   assume_role_name = null   Build into whatever account the ambient
#                             credentials already belong to. This is the
#                             single-account path: export a profile for the
#                             account you want and apply. It is the default.
#
#   assume_role_name = "..."  Hop into a member account through a role the
#                             management account can assume, which is what
#                             OrganizationAccountAccessRole is for. Use this
#                             when one set of credentials builds several
#                             accounts.
#
# account_id is optional. Set it and the plan fails before creating anything if
# the credentials resolve somewhere else; leave it null and the stack builds
# wherever the credentials point, which is convenient and gives up the guard.

provider "aws" {
  region = var.region

  dynamic "assume_role" {
    for_each = var.assume_role_name != null ? [1] : []

    content {
      role_arn     = "arn:aws:iam::${var.account_id}:role/${var.assume_role_name}"
      session_name = "terraform-${var.environment}"
    }
  }

  default_tags {
    tags = local.common_tags
  }
}

# Budgets, Cost Explorer and the AWS/Billing metric namespace only exist in
# us-east-2, whatever region the workload itself runs in. Same credentials,
# different endpoint.
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-2"

  dynamic "assume_role" {
    for_each = var.assume_role_name != null ? [1] : []

    content {
      role_arn     = "arn:aws:iam::${var.account_id}:role/${var.assume_role_name}"
      session_name = "terraform-${var.environment}"
    }
  }

  default_tags {
    tags = local.common_tags
  }
}

data "aws_caller_identity" "current" {}

# Fails the plan early with a clear message if the credentials and the account
# id in the tfvars do not line up, instead of building resources in the wrong
# account and finding out afterwards. Skipped entirely when account_id is null.
resource "terraform_data" "account_guard" {
  count = var.account_id != null ? 1 : 0

  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.current.account_id == var.account_id
      error_message = "Provider resolved to account ${data.aws_caller_identity.current.account_id} but var.account_id is ${var.account_id}. Check your credentials and -var-file."
    }
  }
}
