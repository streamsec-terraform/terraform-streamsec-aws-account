output "organization_id" {
  value = module.organization.organization_id
}

output "scanned_account_count" {
  value = module.organization.scanned_account_count
}

output "template_updates" {
  value = module.organization.template_updates
}

output "log_source_ids" {
  value = merge(module.cloudtrail_logs.log_source_ids, module.network_logs_us.log_source_ids, module.network_logs_eu.log_source_ids, module.waf_logs.log_source_ids)
}

# Give an entry to the owner of a KMS key in another account.
output "kms_key_policy_statements" {
  value = merge(module.cloudtrail_logs.kms_key_policy_statements, module.network_logs_us.kms_key_policy_statements, module.network_logs_eu.kms_key_policy_statements, module.waf_logs.kms_key_policy_statements)
}

output "eks_audit_log_source_id" {
  value = module.eks_audit_logs.log_source_id
}
