# Account-scoped security baseline. Applied once per account, before any
# workload, with the same credentials the workload will use.

provider "aws" {
  region = var.region

  default_tags {
    tags = local.common_tags
  }
}

data "aws_caller_identity" "current" {}

# The same guard the workload stack uses. Everything here is account-wide and
# several things can be created only once per account, so building it into
# the wrong one is both a security gap where it was meant to be and a
# conflict where it landed.
resource "terraform_data" "account_guard" {
  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.current.account_id == var.account_id
      error_message = "Credentials resolve to account ${data.aws_caller_identity.current.account_id} but var.account_id is ${var.account_id}. Check your AWS profile and -var-file."
    }
  }
}
