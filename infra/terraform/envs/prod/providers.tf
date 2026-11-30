# Shared by envs/dev and envs/prod (kept identical).

terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }

  # Bucket comes from backend.hcl:  terraform init -backend-config=backend.hcl
  # S3-native locking (use_lockfile) replaces the DynamoDB lock table.
  backend "s3" {
    key          = "facebyyou-api/terraform.tfstate"
    use_lockfile = true
    encrypt      = true
  }
}

provider "aws" {
  region = var.aws_region

  # Refuse to run against the wrong account: a dev plan can never touch prod.
  allowed_account_ids = [var.aws_account_id]

  default_tags {
    tags = {
      Project     = "FaceByYou"
      Component   = "backend-api"
      Environment = var.environment
      ManagedBy   = "Terraform"
    }
  }
}
