terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Remote state. Create the bucket first with terraform/bootstrap, then run:
  #   terraform init -backend-config=backend.hcl
  # use_lockfile gives native S3 state locking (no DynamoDB table needed).
  backend "s3" {
    key          = "three-tier-app/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}
