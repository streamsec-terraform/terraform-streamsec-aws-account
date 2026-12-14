# terraform-streamsec-aws-account/log-source

Connects S3 buckets of logs (CloudTrail, VPC flow, DNS, ALB, WAF, EKS audit from Firehose) to Stream Security. Each bucket in `bucket_names` becomes one log source with its own stack.

- Run it with credentials of the buckets' account. All buckets in the list get the same settings. For other settings or another account, add another module block.
- The buckets must exist before the plan, and their names must be known at plan. Removing a name removes that bucket's source and stack.
- In the same apply as the onboarding, set `wait_for` (for example `module.org.ready_id`), not `depends_on`: `depends_on` replaces every source on any change of the onboarding module. While `wait_for` is set, Stream does not find the KMS key (on every apply, not only the first): set `kms_key_arn` for a customer managed key. The plan warns when it sees a key that is not used. Removing `wait_for` after the first apply lets Stream find the key only for buckets added later; a source that exists keeps its key, so set `kms_key_arn` for it.
- Each plan shows an in-place update of the Stream stacks: AWS returns the hidden collection token as `****`, so Terraform always sends the real one. The apply changes nothing. For the same reason, `collector_role_arns` and `kms_key_policy_statements` show as known after apply.
- The stack turns on the bucket's EventBridge notifications. If you manage `aws_s3_bucket_notification`, set `eventbridge = true` there.
- Do not use `create_before_destroy`: Stream refuses a second source for the same bucket.

| KMS key of the bucket files | What happens |
|---|---|
| None, SSE-S3, or the AWS managed key | Nothing to do. |
| Customer managed key in the bucket's account | Found at plan. A KMS grant is created. |
| Customer managed key in another account | The plan warns. Give the bucket's entry in the `kms_key_policy_statements` output to the key owner. |

Example: the buckets of a log-archive account.

```hcl
provider "aws" {
  alias   = "log_archive"
  region  = "us-east-1"
  profile = "log-archive"
}

module "logs" {
  source       = "streamsec-terraform/aws-account/streamsec//modules/log-source"
  bucket_names = ["org-cloudtrail-logs", "vpc-flow-logs", "alb-logs"]
  providers    = { aws = aws.log_archive }
  wait_for     = module.org.ready_id # only when the onboarding is in the same root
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
| <a name="input_bucket_names"></a> [bucket\_names](#input\_bucket\_names) | S3 buckets of logs, in the account of the AWS credentials. Each bucket becomes one log source with the settings below. | `list(string)` | n/a | yes |
| <a name="input_bucket_region"></a> [bucket\_region](#input\_bucket\_region) | Region of the buckets when it is not the AWS provider's region. All buckets in bucket\_names must be in it. | `string` | `null` | no |
| <a name="input_delivery_mode"></a> [delivery\_mode](#input\_delivery\_mode) | How new files reach the collector: eventbridge, sqs, sns or controltower. | `string` | `"eventbridge"` | no |
| <a name="input_eks_audit_files"></a> [eks\_audit\_files](#input\_eks\_audit\_files) | The bucket holds EKS audit logs from Firehose. | `bool` | `false` | no |
| <a name="input_folders"></a> [folders](#input\_folders) | Folders for read = only (up to 10) or skip (up to 100). A missing trailing / is added. | `list(string)` | `[]` | no |
| <a name="input_kms_grant"></a> [kms\_grant](#input\_kms\_grant) | Create a KMS grant for the collector role (key in this account only). | `bool` | `true` | no |
| <a name="input_kms_key_account_id"></a> [kms\_key\_account\_id](#input\_kms\_key\_account\_id) | Account of kms\_key\_arn, when the ARN is known only at apply (for example a key made in the same apply). The KMS grant is then decided from it, not from the ARN. Only with kms\_key\_arn. | `string` | `null` | no |
| <a name="input_kms_key_arn"></a> [kms\_key\_arn](#input\_kms\_key\_arn) | KMS key ARN of the files, for every bucket in bucket\_names. null = Stream finds each bucket's key at plan. | `string` | `null` | no |
| <a name="input_read"></a> [read](#input\_read) | all = every file, only = only the folders, skip = every file except the folders. | `string` | `"all"` | no |
| <a name="input_retry_token"></a> [retry\_token](#input\_retry\_token) | Change it to deploy the newest stack template. | `string` | `null` | no |
| <a name="input_stack_timeout_minutes"></a> [stack\_timeout\_minutes](#input\_stack\_timeout\_minutes) | Minutes to wait for the stack and for Stream to read it. | `number` | `30` | no |
| <a name="input_topic_arn"></a> [topic\_arn](#input\_topic\_arn) | SNS topic ARN, for sns and controltower only. | `string` | `null` | no |
| <a name="input_wait_for"></a> [wait\_for](#input\_wait\_for) | A value known only after the account or organization is connected to Stream, and the same after that (for example module.<organization>.ready\_id). Use it instead of depends\_on, which would replace the source on any change of that module. | `string` | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_collector_role_arns"></a> [collector\_role\_arns](#output\_collector\_role\_arns) | ARN of the collector role, per bucket. |
| <a name="output_kms_key_policy_statements"></a> [kms\_key\_policy\_statements](#output\_kms\_key\_policy\_statements) | Key policy statement for a KMS key in another account, per bucket that has a key. |
| <a name="output_log_source_ids"></a> [log\_source\_ids](#output\_log\_source\_ids) | Stream Security log source id, per bucket. |
| <a name="output_stack_ids"></a> [stack\_ids](#output\_stack\_ids) | Id of the CloudFormation stack, per bucket. |
<!-- END_TF_DOCS -->
