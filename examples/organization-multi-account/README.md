# Organization multi-account example

Onboards an AWS organization with log buckets in more than one account and region: the organization, log sources in the log archive account (two regions, with folders and a KMS key) and in a security account, and EKS audit logs in two regions. One log-source module block per account, region and settings. Before the first apply, run `aws cloudformation activate-organizations-access` in the management account. For one central log archive account, see `examples/organization`.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.2 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.0 |
| <a name="requirement_streamsec"></a> [streamsec](#requirement\_streamsec) | >= 1.16.0 |

## Providers

No providers.

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_cloudtrail_logs"></a> [cloudtrail\_logs](#module\_cloudtrail\_logs) | ../../modules/log-source | n/a |
| <a name="module_eks_audit_logs"></a> [eks\_audit\_logs](#module\_eks\_audit\_logs) | ../../modules/eks-audit-logs | n/a |
| <a name="module_network_logs_eu"></a> [network\_logs\_eu](#module\_network\_logs\_eu) | ../../modules/log-source | n/a |
| <a name="module_network_logs_us"></a> [network\_logs\_us](#module\_network\_logs\_us) | ../../modules/log-source | n/a |
| <a name="module_organization"></a> [organization](#module\_organization) | ../../modules/organization | n/a |
| <a name="module_waf_logs"></a> [waf\_logs](#module\_waf\_logs) | ../../modules/log-source | n/a |

## Resources

No resources.

## Inputs

No inputs.

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_eks_audit_log_source_id"></a> [eks\_audit\_log\_source\_id](#output\_eks\_audit\_log\_source\_id) | n/a |
| <a name="output_kms_key_policy_statements"></a> [kms\_key\_policy\_statements](#output\_kms\_key\_policy\_statements) | Give an entry to the owner of a KMS key in another account. |
| <a name="output_log_source_ids"></a> [log\_source\_ids](#output\_log\_source\_ids) | n/a |
| <a name="output_organization_id"></a> [organization\_id](#output\_organization\_id) | n/a |
| <a name="output_scanned_account_count"></a> [scanned\_account\_count](#output\_scanned\_account\_count) | n/a |
| <a name="output_template_updates"></a> [template\_updates](#output\_template\_updates) | n/a |
<!-- END_TF_DOCS -->
