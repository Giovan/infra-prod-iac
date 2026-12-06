terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.60, < 7.0"
    }
  }

  # Empty on purpose; the settings arrive from backend.hcl:
  #
  #   bucket       = "<state bucket in the management account>"
  #   key          = "organization/terraform.tfstate"
  #   region       = "us-east-2"
  #   encrypt      = true
  #   use_lockfile = true
  #
  #   terraform init -backend-config=backend.hcl
  #
  # The block has to be here even though it is empty. Commented out, Terraform
  # has no backend to configure and quietly ignores -backend-config, leaving
  # the organization's state in a local file — which for a stack that owns an
  # organization is the last state you want on one laptop.
  backend "s3" {}
}

provider "aws" {
  region = var.region

  default_tags {
    tags = merge(var.tags, {
      managed_by = "terraform"
      stack      = "10-organization"
    })
  }
}
