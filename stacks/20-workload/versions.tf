terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.60, < 7.0"
    }
  }

  # Declared empty on purpose: every setting arrives from a per-environment
  # partial config, so one working copy can drive several accounts without the
  # bucket name living in version control.
  #
  #   terraform init -reconfigure -backend-config=backends/<env>.hcl
  #
  # This block must exist even though it is empty. Without it Terraform has no
  # backend to configure, silently ignores -backend-config, and falls back to a
  # single local terraform.tfstate that every environment and every account
  # then shares — which is how one apply ends up orphaning what the last one
  # built.
  backend "s3" {}
}
