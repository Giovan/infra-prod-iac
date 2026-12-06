terraform {
  required_version = ">= 1.10.0"

  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = ">= 4.40, < 5.0"
    }
  }

  # Same partial-backend pattern as the other stacks: the bucket/key arrive from
  # backends/<env>.hcl so this checkout can drive more than one environment.
  #
  #   terraform init -reconfigure -backend-config=backends/<env>.hcl
  #
  backend "s3" {}
}
