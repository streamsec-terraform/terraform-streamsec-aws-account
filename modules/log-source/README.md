# terraform-streamsec-aws-account/log-source

Connects one S3 bucket of logs (CloudTrail, VPC flow, DNS, ALB, WAF, EKS audit from Firehose) to Stream Security.

- Run it with credentials of the bucket's account.
- The bucket and the Stream Security account must exist before the plan. Do not put `depends_on` on the module call: its data sources would wait for the apply, and the KMS grant count would be unknown at plan.
- With `delivery_mode = "eventbridge"`, the stack turns on the bucket's EventBridge notifications. If you manage `aws_s3_bucket_notification`, set `eventbridge = true` there.
- Do not use `create_before_destroy`: Stream refuses a second source for the same bucket.

| KMS key of the bucket files | What happens |
|---|---|
| None, SSE-S3, or the AWS managed key | Nothing to do. |
| Customer managed key in the bucket's account | Found at plan (or set `kms_key_arn`). The collector role gets `kms:Decrypt`, and a KMS grant is created (`kms_grant`). |
| Customer managed key in another account | The plan warns. Give the `kms_key_policy_statement` output to the key owner. |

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
| [aws_kms_grant.collector](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_grant) | resource |
| [streamsec_aws_log_source.this](https://registry.terraform.io/providers/streamsec-terraform/streamsec/latest/docs/resources/aws_log_source) | resource |
| [streamsec_aws_log_source_install_ack.this](https://registry.terraform.io/providers/streamsec-terraform/streamsec/latest/docs/resources/aws_log_source_install_ack) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_lambda_function.collector](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/lambda_function) | data source |
| [aws_s3_bucket.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/s3_bucket) | data source |
| [streamsec_aws_account.this](https://registry.terraform.io/providers/streamsec-terraform/streamsec/latest/docs/data-sources/aws_account) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_bucket_name"></a> [bucket\_name](#input\_bucket\_name) | Name of the S3 bucket of logs. It must be in the account of the AWS credentials. | `string` | n/a | yes |
| <a name="input_delivery_mode"></a> [delivery\_mode](#input\_delivery\_mode) | How the collector learns of new files: eventbridge (the stack turns on the bucket's EventBridge notifications; with aws\_s3\_bucket\_notification, set eventbridge = true there), sqs, sns or controltower (both need topic\_arn). | `string` | `"eventbridge"` | no |
| <a name="input_eks_audit_files"></a> [eks\_audit\_files](#input\_eks\_audit\_files) | The bucket holds EKS audit logs from Firehose. | `bool` | `false` | no |
| <a name="input_folders"></a> [folders](#input\_folders) | Folders for read = only (up to 10) or skip (up to 100). A missing trailing / is added. | `list(string)` | `[]` | no |
| <a name="input_kms_grant"></a> [kms\_grant](#input\_kms\_grant) | Create a KMS grant (Decrypt) for the collector role when the key is in this account. | `bool` | `true` | no |
| <a name="input_kms_key_arn"></a> [kms\_key\_arn](#input\_kms\_key\_arn) | KMS key ARN of the bucket files, not an alias. null = found by Stream at plan. | `string` | `null` | no |
| <a name="input_read"></a> [read](#input\_read) | all = every file, only = only the folders, skip = every file except the folders. | `string` | `"all"` | no |
| <a name="input_retry_token"></a> [retry\_token](#input\_retry\_token) | Change it to deploy the newest stack template. | `string` | `null` | no |
| <a name="input_stack_timeout_minutes"></a> [stack\_timeout\_minutes](#input\_stack\_timeout\_minutes) | Minutes to wait for the CloudFormation stack, and for the install to finish in Stream. | `number` | `30` | no |
| <a name="input_topic_arn"></a> [topic\_arn](#input\_topic\_arn) | SNS topic ARN for delivery\_mode sns or controltower. Must be null for the other modes. | `string` | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_collector_role_arn"></a> [collector\_role\_arn](#output\_collector\_role\_arn) | ARN of the collector role. |
| <a name="output_kms_key_policy_statement"></a> [kms\_key\_policy\_statement](#output\_kms\_key\_policy\_statement) | Key policy statement that lets the collector decrypt the bucket files. Give it to the key owner when the key is in another account. null when there is no key. |
| <a name="output_log_source_id"></a> [log\_source\_id](#output\_log\_source\_id) | Stream Security log source id. |
| <a name="output_stack_id"></a> [stack\_id](#output\_stack\_id) | Id of the CloudFormation stack. |
<!-- END_TF_DOCS -->
