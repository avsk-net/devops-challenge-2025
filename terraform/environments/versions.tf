terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Partial backend. Supply the bucket and key per environment:
  #   terraform init -backend-config=backends/staging.hcl
  backend "s3" {
    region       = "ap-southeast-1"
    encrypt      = true
    use_lockfile = true # S3 native locking, no DynamoDB table
  }
}
