variable "name" {
  description = "Name prefix, e.g. facebyyou-dev."
  type        = string
}

variable "cidr_block" {
  description = "VPC CIDR (/16)."
  type        = string
}

variable "az_count" {
  description = "Number of availability zones (2 for HA)."
  type        = number
  default     = 2
}

variable "single_nat_gateway" {
  description = "One shared NAT gateway (cheaper, dev) instead of one per AZ (HA, prod)."
  type        = bool
  default     = true
}

variable "enable_flow_logs" {
  description = "Ship VPC flow logs (rejected traffic) to CloudWatch."
  type        = bool
  default     = false
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "enable_nat_gateway" {
  description = "Create NAT gateway(s) for private subnets. false = no NAT (instances must run in public subnets)."
  type        = bool
  default     = true
}
