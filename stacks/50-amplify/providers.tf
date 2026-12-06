# One Amplify app, in the UrbaniQA account.
#
# Amplify Hosting is standalone — no VPC, no platform dependency — so unlike
# stacks/30-app this does not read the workload state. The only guard it needs
# is that the credentials resolve to the expected account, the same insurance
# the workload stack takes with account_id.

provider "aws" {
  region = var.region

  default_tags {
    tags = local.common_tags
  }
}

data "aws_caller_identity" "current" {}

resource "terraform_data" "account_guard" {
  lifecycle {
    precondition {
      condition     = var.account_id == null || data.aws_caller_identity.current.account_id == var.account_id
      error_message = "Credentials resolve to account ${data.aws_caller_identity.current.account_id}, but account_id is set to ${var.account_id}. Check your AWS profile."
    }
  }
}
