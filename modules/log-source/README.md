# terraform-streamsec-aws-account/log-source

Connects one S3 bucket of logs (CloudTrail, VPC flow, DNS, ALB, WAF, EKS audit from Firehose) to Stream Security.

- Run it with credentials of the bucket's account.
- The bucket must exist before the plan. In the same apply as the account onboarding, add `depends_on` on the module call; then Stream does not find the KMS key at plan, so set `kms_key_arn` for a customer managed key.
- The stack turns on the bucket's EventBridge notifications. If you manage `aws_s3_bucket_notification`, set `eventbridge = true` there.
- Do not use `create_before_destroy`: Stream refuses a second source for the same bucket.

| KMS key of the bucket files | What happens |
|---|---|
| None, SSE-S3, or the AWS managed key | Nothing to do. |
| Customer managed key in the bucket's account | Found at plan. A KMS grant is created. |
| Customer managed key in another account | The plan warns. Give the `kms_key_policy_statement` output to the key owner. |

Several buckets of one account (for example a log-archive account): one module block with `for_each` and that account's AWS provider. Buckets in another account need another module block and provider.

```hcl
provider "aws" {
  alias   = "log_archive"
  region  = "us-east-1"
  profile = "log-archive"
}

module "logs" {
  source      = "streamsec-terraform/aws-account/streamsec//modules/log-source"
  for_each    = toset(["cloudtrail-logs", "vpc-flow-logs", "alb-logs"])
  bucket_name = each.value
  providers   = { aws = aws.log_archive }
}
```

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
| <a name="input_bucket_name"></a> [bucket\_name](#input\_bucket\_name) | S3 bucket of logs, in the account of the AWS credentials. | `string` | n/a | yes |
| <a name="input_delivery_mode"></a> [delivery\_mode](#input\_delivery\_mode) | How new files reach the collector: eventbridge, sqs, sns or controltower. | `string` | `"eventbridge"` | no |
| <a name="input_eks_audit_files"></a> [eks\_audit\_files](#input\_eks\_audit\_files) | The bucket holds EKS audit logs from Firehose. | `bool` | `false` | no |
| <a name="input_folders"></a> [folders](#input\_folders) | Folders for read = only (up to 10) or skip (up to 100). A missing trailing / is added. | `list(string)` | `[]` | no |
| <a name="input_kms_grant"></a> [kms\_grant](#input\_kms\_grant) | Create a KMS grant for the collector role (key in this account only). | `bool` | `true` | no |
| <a name="input_kms_key_arn"></a> [kms\_key\_arn](#input\_kms\_key\_arn) | KMS key ARN of the bucket files. null = Stream finds it at plan. | `string` | `null` | no |
| <a name="input_read"></a> [read](#input\_read) | all = every file, only = only the folders, skip = every file except the folders. | `string` | `"all"` | no |
| <a name="input_retry_token"></a> [retry\_token](#input\_retry\_token) | Change it to deploy the newest stack template. | `string` | `null` | no |
| <a name="input_stack_timeout_minutes"></a> [stack\_timeout\_minutes](#input\_stack\_timeout\_minutes) | Minutes to wait for the stack and for Stream to read it. | `number` | `30` | no |
| <a name="input_topic_arn"></a> [topic\_arn](#input\_topic\_arn) | SNS topic ARN, for sns and controltower only. | `string` | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_collector_role_arn"></a> [collector\_role\_arn](#output\_collector\_role\_arn) | ARN of the collector role. |
| <a name="output_kms_key_policy_statement"></a> [kms\_key\_policy\_statement](#output\_kms\_key\_policy\_statement) | Key policy statement for a KMS key in another account. null without a key. |
| <a name="output_log_source_id"></a> [log\_source\_id](#output\_log\_source\_id) | Stream Security log source id. |
| <a name="output_stack_id"></a> [stack\_id](#output\_stack\_id) | Id of the CloudFormation stack. |
<!-- END_TF_DOCS -->
