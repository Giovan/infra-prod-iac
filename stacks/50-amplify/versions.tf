terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.60, < 7.0"
    }
  }

  # Empty on purpose: each Amplify app supplies its own partial backend config,
  # so one working copy can drive several apps without any bucket name in
  # version control.
  #
  #   terraform init -reconfigure -backend-config=backends/<app>.hcl
  #
  # The block must exist even empty, or Terraform ignores -backend-config and
  # falls back to a single shared local state.
  backend "s3" {}
}
