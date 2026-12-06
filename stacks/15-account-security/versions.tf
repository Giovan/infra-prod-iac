terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.60, < 7.0"
    }
  }

  # Empty on purpose; settings arrive from backends/<env>.hcl. The block must
  # exist or -backend-config is silently ignored and the state lands in a local
  # file — see stacks/20-workload/versions.tf for the longer version.
  backend "s3" {}
}
