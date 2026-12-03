output "log_source_id" {
  description = "Stream Security log source id."
  value       = streamsec_aws_log_source.this.id
}

output "stack_id" {
  description = "Id of the CloudFormation stack."
  value       = aws_cloudformation_stack.this.id
}

output "collector_role_arn" {
  description = "ARN of the collector role."
  value       = data.aws_lambda_function.collector.role
}

output "kms_key_policy_statement" {
  description = "Key policy statement for a KMS key in another account. null without a key."
  value = local.kms_key_arn == null ? null : jsonencode({
    Sid       = "StreamSecurityLogCollector"
    Effect    = "Allow"
    Principal = { AWS = data.aws_lambda_function.collector.role }
    Action    = "kms:Decrypt"
    Resource  = "*"
    Condition = { StringEquals = { "kms:ViaService" = "s3.${data.aws_s3_bucket.this.bucket_region}.amazonaws.com" } }
  })
}
