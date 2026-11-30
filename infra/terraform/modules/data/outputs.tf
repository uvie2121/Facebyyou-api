output "table_names" {
  description = "Map of logical table name => DynamoDB table name."
  value       = { for k, t in aws_dynamodb_table.this : k => t.name }
}

output "table_arns" {
  value = [for t in aws_dynamodb_table.this : t.arn]
}

output "uploads_bucket" {
  value = aws_s3_bucket.uploads.bucket
}

output "uploads_bucket_arn" {
  value = aws_s3_bucket.uploads.arn
}
