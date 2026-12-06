terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = ">= 2.4"
    }
  }

  # Declared empty on purpose: every setting arrives from a per-environment
  # partial config, so no bucket name lives in version control.
  #
  #   terraform init -reconfigure -backend-config=backends/<env>.hcl
  #
  # The block must exist even though it is empty; without it Terraform
  # ignores -backend-config and falls back to local state.
  backend "s3" {}
}
