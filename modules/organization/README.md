# terraform-streamsec-aws-account/organization

Connects a whole AWS organization to Stream Security (posture scan and real-time).

- Run it in the management account.
- Trusted access for CloudFormation StackSets must be on in AWS Organizations: `aws cloudformation activate-organizations-access` in the management account.
- Real-time needs a logging organization trail.
- It covers scan and real-time only. For identity (CloudTrail bucket) and other log buckets, use `modules/log-source`. For EKS audit, use `modules/eks-audit-logs`. For the rest, use the existing modules.
- Account lists change scanning only. Roles and collectors go to every account in the OUs.
- Keep the accounts of your log sources (log-source, eks-audit-logs) scanned. If an account list leaves one out, Stream removes it, and when it comes back it has a new Stream id, so its log sources are replaced.
- Give top-level OUs only.
- `exclude_account_tags` is read at each plan. A newly tagged account is excluded at the next apply (with `auto_onboard = true`, Stream can scan it until then). Big organizations plan slower (one tag call per account).
- Any stack change also takes the newest `-latest` template. To take an update listed in `template_updates`, set `retry_token` to its value.
- A `retry_token` change updates both stacks (access and install).
- `realtime_regions = null` keeps what Stream found, which can mean real-time off.
- If the install stack create runs past `stack_timeout_minutes`, run `terraform untaint` on `aws_cloudformation_stack.install` instead of letting the next apply replace it.
- Each plan shows an in-place update of the Stream stacks: AWS returns the hidden collection token as `****`, so Terraform always sends the real one. Because of this, every apply also takes the newest `-latest` template, if Stream published one.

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
| [aws_cloudformation_stack.access](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudformation_stack) | resource |
| [aws_cloudformation_stack.install](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudformation_stack) | resource |
| [streamsec_aws_organization.this](https://registry.terraform.io/providers/streamsec-terraform/streamsec/latest/docs/resources/aws_organization) | resource |
| [streamsec_aws_organization_connect.this](https://registry.terraform.io/providers/streamsec-terraform/streamsec/latest/docs/resources/aws_organization_connect) | resource |
| [streamsec_aws_organization_install_ack.this](https://registry.terraform.io/providers/streamsec-terraform/streamsec/latest/docs/resources/aws_organization_install_ack) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_organizations_organization.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/organizations_organization) | data source |
| [aws_organizations_organizational_unit_descendant_organizational_units.all](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/organizations_organizational_unit_descendant_organizational_units) | data source |
| [aws_organizations_resource_tags.account](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/organizations_resource_tags) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_auto_onboard"></a> [auto\_onboard](#input\_auto\_onboard) | Scan new accounts in the connected OUs automatically. Not with included\_account\_ids, which is exact. | `bool` | `true` | no |
| <a name="input_display_name"></a> [display\_name](#input\_display\_name) | Name of the organization in Stream Security. Default: the AWS organization id. A later change is refused. | `string` | `null` | no |
| <a name="input_exclude_account_tags"></a> [exclude\_account\_tags](#input\_exclude\_account\_tags) | Accounts that have every key/value of this map are not scanned. Read at each plan. | `map(string)` | `{}` | no |
| <a name="input_excluded_account_ids"></a> [excluded\_account\_ids](#input\_excluded\_account\_ids) | Account ids Stream does not scan. | `list(string)` | `[]` | no |
| <a name="input_included_account_ids"></a> [included\_account\_ids](#input\_included\_account\_ids) | Scan only these account ids; accounts that join later are not scanned. Not allowed together with excluded\_account\_ids or exclude\_account\_tags. | `list(string)` | `[]` | no |
| <a name="input_management_collector"></a> [management\_collector](#input\_management\_collector) | Also deploy the collectors in the management account. A later change is refused. | `bool` | `false` | no |
| <a name="input_organizational_units"></a> [organizational\_units](#input\_organizational\_units) | Organizational units to connect. Each entry is an OU name, an OU id (ou-...), or the root (Root or r-...). Give top-level OUs only. | `list(string)` | n/a | yes |
| <a name="input_realtime_regions"></a> [realtime\_regions](#input\_realtime\_regions) | Regions for real-time events. null = what Stream found, which can mean real-time off. [] = real-time off. A non-empty list must contain us-east-1. | `list(string)` | `null` | no |
| <a name="input_regions_to_skip"></a> [regions\_to\_skip](#input\_regions\_to\_skip) | Regions Stream does not scan. Must not contain us-east-1. | `list(string)` | `[]` | no |
| <a name="input_retry_token"></a> [retry\_token](#input\_retry\_token) | Any string. A change updates both stacks (access and install). Set it to a value in the template\_updates output to take that update. | `string` | `""` | no |
| <a name="input_stack_timeout_minutes"></a> [stack\_timeout\_minutes](#input\_stack\_timeout\_minutes) | Minutes to wait for each CloudFormation stack, and for the install to finish in Stream. | `number` | `60` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags for the CloudFormation stacks. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_install_stack_id"></a> [install\_stack\_id](#output\_install\_stack\_id) | Id of the install CloudFormation stack. |
| <a name="output_organization_id"></a> [organization\_id](#output\_organization\_id) | Stream Security organization id. |
| <a name="output_ready_id"></a> [ready\_id](#output\_ready\_id) | Known when Stream has finished the first install, then the same. Pass it to wait\_for of log-source and eks-audit-logs. |
| <a name="output_role_name"></a> [role\_name](#output\_role\_name) | Name of the Stream Security IAM role. |
| <a name="output_scanned_account_count"></a> [scanned\_account\_count](#output\_scanned\_account\_count) | Number of accounts Stream scans. |
| <a name="output_template_updates"></a> [template\_updates](#output\_template\_updates) | Template updates Stream reports. To take one, set retry\_token to its retry\_token value. |
<!-- END_TF_DOCS -->
