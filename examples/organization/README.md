# Organization example

Connects the OUs `Production` and `Staging` of an AWS organization. Use the credentials of the management account. See `modules/organization` for the rules.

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
| <a name="module_organization"></a> [organization](#module\_organization) | ../../modules/organization | n/a |

## Resources

No resources.

## Inputs

No inputs.

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_organization_id"></a> [organization\_id](#output\_organization\_id) | n/a |
| <a name="output_scanned_account_count"></a> [scanned\_account\_count](#output\_scanned\_account\_count) | n/a |
| <a name="output_template_updates"></a> [template\_updates](#output\_template\_updates) | n/a |
<!-- END_TF_DOCS -->
