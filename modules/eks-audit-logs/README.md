# terraform-streamsec-aws-account/eks-audit-logs

Sends EKS audit logs to Stream Security, for the account of the AWS credentials or for organizational units.

- Without `organizational_units`: the account of the AWS credentials. The Stream Security account must exist before the plan.
- With `organizational_units`: run it with credentials of the management account. Pass `organization_id = module.<organization>.organization_id` so Stream can read the StackSet. Connect the organization first, or add `depends_on = [module.<organization>]` to this module call: Stream refuses a source for an organization that is not connected yet.
- A change of `regions` replaces an organization source.
- Do not use `create_before_destroy`: Stream refuses a second source for the same EKS account.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.2 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.0 |
| <a name="requirement_streamsec"></a> [streamsec](#requirement\_streamsec) | >= 1.17.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 6.0 |
| <a name="provider_streamsec"></a> [streamsec](#provider\_streamsec) | >= 1.17.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [aws_cloudformation_stack.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudformation_stack) | resource |
| [streamsec_aws_log_source.this](https://registry.terraform.io/providers/streamsec-terraform/streamsec/latest/docs/resources/aws_log_source) | resource |
| [streamsec_aws_log_source_install_ack.this](https://registry.terraform.io/providers/streamsec-terraform/streamsec/latest/docs/resources/aws_log_source_install_ack) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_organizations_organization.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/organizations_organization) | data source |
| [aws_organizations_organizational_unit_descendant_organizational_units.all](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/organizations_organizational_unit_descendant_organizational_units) | data source |
| [streamsec_aws_account.this](https://registry.terraform.io/providers/streamsec-terraform/streamsec/latest/docs/data-sources/aws_account) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_organization_id"></a> [organization\_id](#input\_organization\_id) | Stream Security id of the connected organization (module.<organization>.organization\_id). Lets Stream read the StackSet. Only with organizational\_units. Connect the organization first, or add depends\_on = [module.<organization>] to this module call. | `string` | `null` | no |
| <a name="input_organizational_units"></a> [organizational\_units](#input\_organizational\_units) | Organizational units to connect: OU names, OU ids (ou-...), or the root (Root or r-...). Empty = only the account of the AWS credentials. | `list(string)` | `[]` | no |
| <a name="input_regions"></a> [regions](#input\_regions) | Regions of the EKS clusters. A change replaces an organization source. | `list(string)` | n/a | yes |
| <a name="input_retry_token"></a> [retry\_token](#input\_retry\_token) | Change it to deploy the newest stack template and re-run failed StackSet instances. | `string` | `null` | no |
| <a name="input_stack_timeout_minutes"></a> [stack\_timeout\_minutes](#input\_stack\_timeout\_minutes) | Minutes to wait for the CloudFormation stack, and for the install to finish in Stream. | `number` | `30` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_log_source_id"></a> [log\_source\_id](#output\_log\_source\_id) | Stream Security log source id. |
| <a name="output_stack_id"></a> [stack\_id](#output\_stack\_id) | Id of the CloudFormation stack. |
<!-- END_TF_DOCS -->
