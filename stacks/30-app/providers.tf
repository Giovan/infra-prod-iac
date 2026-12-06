# One application, in the account the platform was built into.
#
# The platform stack is the source of truth for where that is: this stack reads
# its state and checks the account it recorded against the credentials in hand,
# so an app cannot be built into an account its VPC does not exist in.

provider "aws" {
  region = local.platform.region

  default_tags {
    tags = local.common_tags
  }
}

data "aws_caller_identity" "current" {}

# The shared stack's state. Read-only: this stack never writes to it, and
# nothing here can modify a platform resource.
data "terraform_remote_state" "platform" {
  backend = "s3"

  config = {
    bucket = var.platform_state_bucket
    key    = var.platform_state_key
    region = var.platform_state_region
  }
}

# Fails the plan before anything is created if the credentials and the
# platform's account do not line up — the same guard the workload stack uses,
# except the expected account is read from the platform rather than typed
# again here, so the two can never disagree.
resource "terraform_data" "account_guard" {
  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.current.account_id == local.platform.account_id
      error_message = "Credentials resolve to account ${data.aws_caller_identity.current.account_id}, but the platform state was built in ${local.platform.account_id}. Check your AWS profile."
    }
  }
}
