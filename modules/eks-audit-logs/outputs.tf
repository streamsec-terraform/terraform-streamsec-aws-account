output "log_source_id" {
  description = "Stream Security log source id."
  value       = streamsec_aws_log_source.this.id
}

output "stack_id" {
  description = "Id of the CloudFormation stack."
  value       = aws_cloudformation_stack.this.id
}
