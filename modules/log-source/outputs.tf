output "log_source_ids" {
  description = "Stream Security log source id, per bucket."
  value       = { for b, s in streamsec_aws_log_source.this : b => s.id }
}

output "stack_ids" {
  description = "Id of the CloudFormation stack, per bucket."
  value       = { for b, s in aws_cloudformation_stack.this : b => s.id }
}

output "collector_role_arns" {
  description = "ARN of the collector role, per bucket."
  value       = { for b, f in data.aws_lambda_function.collector : b => f.role }
}

output "kms_key_policy_statements" {
  description = "Key policy statement for a KMS key in another account, per bucket that has a key."
  value = {
    for b, key in local.kms_keys : b => jsonencode({
      Sid       = "StreamSecurityLogCollector"
      Effect    = "Allow"
      Principal = { AWS = data.aws_lambda_function.collector[b].role }
      Action    = "kms:Decrypt"
      Resource  = "*"
      Condition = { StringEquals = { "kms:ViaService" = "s3.${data.aws_s3_bucket.this[b].bucket_region}.amazonaws.com" } }
    }) if key != null
  }
}
