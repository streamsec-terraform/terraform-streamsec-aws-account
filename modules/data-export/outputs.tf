output "role_arn" {
  description = "ARN of the role RDS exports write as"
  value       = aws_iam_role.this.arn
}

output "bucket_name" {
  description = "Name of the bucket the exports are written to"
  value       = aws_s3_bucket.this.bucket
}

output "bucket_arn" {
  description = "ARN of the bucket the exports are written to"
  value       = aws_s3_bucket.this.arn
}

output "key_arn" {
  description = "ARN of the KMS key the exports are encrypted with"
  value       = aws_kms_key.this.arn
}
