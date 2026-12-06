terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.60, < 7.0"
    }
  }

  # Organization-level, like 40-organization-guardrails: the state belongs in
  # the management account's bucket, not on a laptop. Create backend.hcl here
  # before initialising:
  #
  #   bucket       = "<state bucket in the management account>"
  #   key          = "identity/terraform.tfstate"
  #   region       = "us-east-2"
  #   encrypt      = true
  #   use_lockfile = true
  backend "s3" {}
}
