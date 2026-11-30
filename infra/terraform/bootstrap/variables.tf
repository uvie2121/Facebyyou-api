variable "aws_account_id" {
  description = "AWS account this bootstrap targets (guards against applying in the wrong account)."
  type        = string
}

variable "aws_region" {
  description = "Region for the state bucket and IAM-adjacent resources."
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment that lives in this account: dev | prod."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "github_repo" {
  description = "GitHub owner/repo whose workflows may assume the CI roles."
  type        = string
  default     = "uvie2121/Facebyyou-api"
}

variable "apply_github_environment" {
  description = "Protected GitHub environment whose jobs may assume the apply role (dev-infra | production)."
  type        = string
}
