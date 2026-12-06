terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.60, < 7.0"

      # Budgets, Cost Explorer and the AWS/Billing metric namespace only exist
      # in us-east-2, whatever region the workload runs in.
      configuration_aliases = [aws.us_east_1]
    }
  }
}
