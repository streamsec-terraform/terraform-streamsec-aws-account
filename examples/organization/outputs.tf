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
  value = module.log_sources.log_source_ids
}

output "eks_audit_log_source_id" {
  value = module.eks_audit_logs.log_source_id
}
