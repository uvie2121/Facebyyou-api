variable "name_prefix" {
  type = string
}

variable "environment" {
  description = "dev | prod"
  type        = string
}

# --- Network ---
variable "vpc_id" {
  type = string
}

variable "public_subnet_ids" {
  type = list(string)
}

variable "private_subnet_ids" {
  type = list(string)
}

variable "instances_in_public_subnets" {
  description = "Run instances in public subnets with a public IP (for environments without NAT)."
  type        = bool
  default     = false
}

variable "use_spot" {
  description = "Run the ASG on Spot instances (non-production only)."
  type        = bool
  default     = false
}

variable "spot_instance_types" {
  description = "Extra instance types Spot may use besides instance_type (same vCPU/memory)."
  type        = list(string)
  default     = []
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

variable "asg_desired_capacity" {
  type = number
}

variable "cpu_target_utilization" {
  description = "Target-tracking scaling on average CPU."
  type        = number
  default     = 60
}

variable "root_volume_size_gb" {
  description = "Root volume (OS + Docker images; the API image is ~1.5 GB)."
  type        = number
  default     = 30
}

variable "detailed_monitoring" {
  description = "1-minute EC2 metrics."
  type        = bool
  default     = false
}

# --- Ingress ---
variable "domain_name" {
  description = "Public API hostname, e.g. api-dev.example.com. null = no TLS; plain HTTP on the ALB address."
  type        = string
  default     = null
}

variable "route53_zone_id" {
  description = "Hosted zone for domain_name in THIS account. When null, ACM validation and the DNS alias are left to you (see outputs)."
  type        = string
  default     = null
}

variable "alb_deletion_protection" {
  type    = bool
  default = false
}

# --- Data dependencies ---
variable "table_names" {
  description = "Logical table name => DynamoDB table name (from modules/data)."
  type        = map(string)
}

variable "table_arns" {
  type = list(string)
}

variable "uploads_bucket" {
  type = string
}

variable "uploads_bucket_arn" {
  type = string
}

# --- Configuration & secrets ---
variable "app_config" {
  description = "Extra non-secret app settings (KEY => value), stored as SSM parameters. Table/bucket names are added automatically."
  type        = map(string)
  default     = {}
}

variable "app_secret_name" {
  description = "Secrets Manager name for the app secrets JSON. Defaults to <prefix>-<env>/app-secrets."
  type        = string
  default     = null
}

variable "secret_recovery_window_days" {
  type    = number
  default = 7
}

variable "log_retention_days" {
  type = number
}
