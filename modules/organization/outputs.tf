output "organization_id" {
  description = "Stream Security organization id."
  value       = streamsec_aws_organization.this.id
}

output "role_name" {
  description = "Name of the Stream Security IAM role."
  value       = streamsec_aws_organization.this.role_name
}

output "install_stack_id" {
  description = "Id of the install CloudFormation stack. Known once the organization is connected; pass it to wait_for of log-source and eks-audit-logs."
  value       = aws_cloudformation_stack.install.id
}

output "scanned_account_count" {
  description = "Number of accounts Stream scans."
  value       = streamsec_aws_organization_install_ack.this.scanned_account_count
}

output "template_updates" {
  description = "Template updates Stream reports. To take one, set retry_token to its retry_token value."
  value       = streamsec_aws_organization_install_ack.this.template_updates
}
