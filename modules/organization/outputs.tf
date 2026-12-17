output "organization_id" {
  description = "Stream Security organization id."
  value       = streamsec_aws_organization.this.id
}

output "role_name" {
  description = "Name of the Stream Security IAM role."
  value       = streamsec_aws_organization.this.role_name
}

output "install_stack_id" {
  description = "Id of the install CloudFormation stack."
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

output "ready_id" {
  description = "Known when Stream has finished the first install, then the same. Pass it to wait_for of log-source and eks-audit-logs."
  # The prefix tells Terraform that the value is not null before it is known, so wait_for == null is known at plan.
  value = "ready-${streamsec_aws_organization_install_ack.this.id}"
}
