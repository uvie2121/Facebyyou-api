terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  # Bootstrap starts with local state (the bucket does not exist yet). After the
  # first apply, migrate it into the bucket it created:
  #   terraform init -migrate-state \
  #     -backend-config="bucket=facebyyou-tfstate-<account_id>" \
  #     -backend-config="key=bootstrap/terraform.tfstate" \
  #     -backend-config="region=<region>"
  # The block below is already active; pass -backend=false for a fresh local
  # bootstrap of a new account, then migrate. See docs/DEVOPS.md.
  backend "s3" {
    use_lockfile = true
    encrypt      = true
  }
}

provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.aws_account_id]

  default_tags {
    tags = {
      Project     = "FaceByYou"
      Environment = var.environment
      ManagedBy   = "Terraform"
      Stack       = "bootstrap"
    }
  }
}
