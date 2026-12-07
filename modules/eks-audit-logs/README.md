# terraform-streamsec-aws-account/eks-audit-logs

Sends EKS audit logs to Stream Security, for the account of the AWS credentials or for organizational units.

- Without `organizational_units`: the account of the AWS credentials. The Stream Security account must exist before the plan.
- With `organizational_units`: run it in the management account. Set `organization_id = module.<organization>.organization_id` and `wait_for = module.<organization>.ready_id` (not `depends_on`, which replaces the source on any change of the organization module).
- A change of `regions` replaces an organization source.
- Run it with the AWS provider in the Stream stack region of the account or organization (default `us-east-1`); Stream gives that region only at apply.
- Do not use `create_before_destroy`: Stream refuses a second source for the same EKS account.
- Each plan shows an in-place update of the Stream stacks: AWS returns the hidden collection token as `****`, so Terraform always sends the real one. The apply changes nothing.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.2 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.0 |
| <a name="requirement_streamsec"></a> [streamsec](#requirement\_streamsec) | >= 1.16.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 6.0 |
| <a name="provider_streamsec"></a> [streamsec](#provider\_streamsec) | >= 1.16.0 |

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
| <a name="input_organization_id"></a> [organization\_id](#input\_organization\_id) | Stream id of the connected organization (module.<organization>.organization\_id). Only with organizational\_units. | `string` | `null` | no |
| <a name="input_organizational_units"></a> [organizational\_units](#input\_organizational\_units) | OU names, OU ids or Root. Empty = only the account of the AWS credentials. | `list(string)` | `[]` | no |
| <a name="input_regions"></a> [regions](#input\_regions) | Regions of the EKS clusters. A change replaces an organization source. | `list(string)` | n/a | yes |
| <a name="input_retry_token"></a> [retry\_token](#input\_retry\_token) | Change it to deploy the newest template and re-run failed StackSet instances. | `string` | `null` | no |
| <a name="input_stack_timeout_minutes"></a> [stack\_timeout\_minutes](#input\_stack\_timeout\_minutes) | Minutes to wait for the stack and for Stream to read it. | `number` | `30` | no |
| <a name="input_wait_for"></a> [wait\_for](#input\_wait\_for) | A value known only after the account or organization is connected to Stream, and the same after that (for example module.<organization>.ready\_id). Use it instead of depends\_on, which would replace the source on any change of that module. | `string` | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_log_source_id"></a> [log\_source\_id](#output\_log\_source\_id) | Stream Security log source id. |
| <a name="output_stack_id"></a> [stack\_id](#output\_stack\_id) | Id of the CloudFormation stack. |
<!-- END_TF_DOCS -->
