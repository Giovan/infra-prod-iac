# SES domain identity and the send policy, for the UrbaniQA account.
#
# SES is account/region-scoped shared infra (the auth app sends through it, and
# others may later), so it is its own small stack rather than per-app. It does
# not depend on the workload platform. DNS lives in Cloudflare: this stack
# declares the identity and prints the records to create, the same two-step
# the ALB certificate uses.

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
      error_message = "Credentials resolve to account ${data.aws_caller_identity.current.account_id}, but account_id is ${var.account_id}. Check your AWS profile."
    }
  }
}
