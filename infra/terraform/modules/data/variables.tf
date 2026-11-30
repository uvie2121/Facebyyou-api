variable "name_prefix" {
  description = "Resource name prefix (facebyyou)."
  type        = string
}

variable "environment" {
  description = "dev | prod"
  type        = string
}

variable "deletion_protection" {
  description = "Enable DynamoDB deletion protection (prod)."
  type        = bool
}

variable "upload_expiration_days" {
  description = "Days after which raw uploads expire."
  type        = number
  default     = 30
}

variable "cors_allowed_origins" {
  description = "Origins allowed to use presigned S3 URLs from a browser. Native mobile apps do not send Origin, so this can stay narrow."
  type        = list(string)
}
