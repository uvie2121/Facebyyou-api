# Shared by envs/dev and envs/prod (kept identical).

variable "aws_account_id" {
  description = "Account this environment lives in. The provider refuses to run against any other."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit AWS account ID (replace the placeholder)."
  }
}

variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "environment" {
  description = "dev | prod"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

# --- Network ---
variable "vpc_cidr" {
  type = string
}

variable "enable_nat_gateway" {
  description = "false = no NAT; instances run in public subnets (cheaper, dev only)."
  type        = bool
}

variable "single_nat_gateway" {
  type = bool
}

variable "use_spot" {
  description = "Spot instances (cheaper, may be interrupted; dev only)."
  type        = bool

  validation {
    condition     = !(var.use_spot && var.environment == "prod")
    error_message = "Spot instances are not allowed in prod."
  }
}

variable "spot_instance_types" {
  type    = list(string)
  default = []
}

variable "enable_flow_logs" {
  type = bool
}

# --- Compute ---
variable "instance_type" {
  type = string
}

variable "asg_min_size" {
  type = number
}

variable "asg_max_size" {
  type = number
}

variable "detailed_monitoring" {
  type = bool
}

# --- Ingress ---
variable "domain_name" {
  description = "Public API hostname. null = plain HTTP on the ALB address (dev only)."
  type        = string
  default     = null

  validation {
    condition     = var.domain_name == null ? true : !strcontains(var.domain_name, "REPLACE_ME")
    error_message = "Set domain_name to a real hostname."
  }

  validation {
    condition     = var.domain_name != null || var.environment != "prod"
    error_message = "prod must have a domain_name (HTTPS)."
  }
}

variable "route53_zone_id" {
  description = "Route53 zone for domain_name in this account, or null to manage DNS yourself."
  type        = string
  default     = null
}

# --- Data ---
variable "deletion_protection" {
  description = "DynamoDB/ALB deletion protection and 30-day secret recovery (prod)."
  type        = bool
}

variable "upload_expiration_days" {
  type    = number
  default = 30
}

variable "s3_cors_allowed_origins" {
  type = list(string)

  validation {
    condition     = alltrue([for o in var.s3_cors_allowed_origins : !strcontains(o, "REPLACE_ME")])
    error_message = "Set s3_cors_allowed_origins to real origins."
  }
}

# --- App config ---
variable "app_config" {
  description = "Non-secret app settings stored as SSM parameters (see modules/app/config.tf)."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for v in values(var.app_config) : !strcontains(v, "REPLACE_ME")])
    error_message = "Replace REPLACE_ME placeholders in app_config."
  }
}

variable "app_secret_name" {
  description = "Override the app secret name (dev reuses its pre-existing secret)."
  type        = string
  default     = null
}

variable "log_retention_days" {
  type = number
}

# --- Monitoring ---
variable "alarm_email" {
  type    = string
  default = null
}

# --- CI/CD ---
variable "github_repo" {
  type    = string
  default = "uvie2121/Facebyyou-api"
}

variable "github_deploy_environment" {
  description = "GitHub environment allowed to deploy here (dev | production)."
  type        = string
}

variable "github_allow_main_branch" {
  description = "Let main-branch jobs outside an environment push images (dev build job)."
  type        = bool
  default     = false
}

variable "ecr_pull_trusted_environments" {
  description = "GitHub environments allowed to pull images from this account's ECR (dev: [\"production\"] for promotion)."
  type        = list(string)
  default     = []
}
