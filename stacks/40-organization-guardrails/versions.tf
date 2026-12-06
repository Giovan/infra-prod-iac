terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.60, < 7.0"
    }
  }

  # Owns organization-wide controls, so its state belongs in S3 in the
  # management account, not on a laptop. Create backend.hcl there before
  # initialising:
  #
  #   bucket       = "<state bucket in the management account>"
  #   key          = "organization-guardrails/terraform.tfstate"
  #   region       = "us-east-2"
  #   encrypt      = true
  #   use_lockfile = true
  backend "s3" {}
}
