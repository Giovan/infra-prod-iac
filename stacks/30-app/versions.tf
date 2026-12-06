terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.60, < 7.0"
    }
  }

  # Declared empty on purpose: every setting arrives from a per-app partial
  # config, so one working copy can drive many applications without any bucket
  # name living in version control.
  #
  #   terraform init -reconfigure -backend-config=backends/<app>.hcl
  #
  # This block must exist even though it is empty. Without it Terraform has no
  # backend to configure, silently ignores -backend-config, and falls back to
  # one local terraform.tfstate that every app then shares — which is how
  # applying the second app destroys the first.
  backend "s3" {}
}
