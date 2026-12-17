# Organization example

Onboards an AWS organization in one root: the organization (OUs `Production` and `Staging`), its log sources (a list of buckets in one central log archive account), and its EKS audit logs. Use the credentials of the management account, and a role in the log archive account. Before the first apply, run `aws cloudformation activate-organizations-access` in the management account. For buckets in more than one account or region, see `examples/organization-multi-account`.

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
| <a name="module_eks_audit_logs"></a> [eks\_audit\_logs](#module\_eks\_audit\_logs) | ../../modules/eks-audit-logs | n/a |
| <a name="module_log_sources"></a> [log\_sources](#module\_log\_sources) | ../../modules/log-source | n/a |
| <a name="module_organization"></a> [organization](#module\_organization) | ../../modules/organization | n/a |

## Resources

No resources.

## Inputs

No inputs.

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_eks_audit_log_source_id"></a> [eks\_audit\_log\_source\_id](#output\_eks\_audit\_log\_source\_id) | n/a |
| <a name="output_log_source_ids"></a> [log\_source\_ids](#output\_log\_source\_ids) | n/a |
| <a name="output_organization_id"></a> [organization\_id](#output\_organization\_id) | n/a |
| <a name="output_scanned_account_count"></a> [scanned\_account\_count](#output\_scanned\_account\_count) | n/a |
| <a name="output_template_updates"></a> [template\_updates](#output\_template\_updates) | n/a |
<!-- END_TF_DOCS -->
