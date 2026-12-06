# The test runner lives in the account and VPC the platform was built into.
# The platform's state says where that is; the guard below refuses to build
# a runner into an account whose private subnets it cannot join.

provider "aws" {
  region = local.platform.region

  default_tags {
    tags = local.common_tags
  }
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

# Read-only: nothing here writes to or modifies a platform resource.
data "terraform_remote_state" "platform" {
  backend = "s3"

  config = {
    bucket = var.platform_state_bucket
    key    = var.platform_state_key
    region = var.platform_state_region
  }
}

resource "terraform_data" "account_guard" {
  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.current.account_id == local.platform.account_id
      error_message = "Credentials resolve to account ${data.aws_caller_identity.current.account_id}, but the platform state was built in ${local.platform.account_id}. Check your AWS profile."
    }
  }
}
