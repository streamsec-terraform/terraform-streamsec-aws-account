# terraform-streamsec-aws-account/volume-scanner

Terraform module for the Stream Agentless Scanner. It scans your EC2 instances, Lambda functions and Fargate task images for vulnerabilities, with no agents on your instances and no credentials given to Stream Security.

A small Fargate task, the orchestrator, runs on a schedule (daily by default) and starts worker tasks, which snapshot your EBS volumes, read the installed packages and send them to Stream Security. Workers start on Fargate Spot and are retried on regular Fargate. Old snapshots are cleaned up automatically. Deploy one module instance per region you want scanned. The scanner can also scan other AWS accounts: see [Scanning other accounts](#scanning-other-accounts-hub-and-spoke).

This is the Terraform alternative to the CloudFormation stack in the console (**Integrations → Vulnerability Scanners → Stream Agentless Scanner**). Use one or the other in a region, not both. If the console stack is already deployed in a region, delete it first; the module stops with an error until you do.

> **First-time setup: run `terraform apply` twice.** Your Stream Security account must exist before this module can run.
> ```bash
> # Replace "account" with the name you gave the Stream Security account module
> terraform apply -target=module.account
> terraform apply
> ```

## Usage

```hcl
# Basic: the module creates a small dedicated VPC for the scanner
module "volume_scanner_us_east_1" {
  source      = "streamsec-terraform/aws-account/streamsec//modules/volume-scanner"
  customer_id = "your-workspace-id"
  providers = {
    aws = aws.us-east-1
  }
  depends_on = [module.account]
}

# Run the scanner in your own private subnets instead
module "volume_scanner_us_east_2" {
  source             = "streamsec-terraform/aws-account/streamsec//modules/volume-scanner"
  customer_id        = "your-workspace-id"
  create_scanner_vpc = false
  vpc_id             = "vpc-0123456789abcdef0"
  subnet_ids         = ["subnet-0123456789abcdef0"]
  providers = {
    aws = aws.us-east-2
  }
  depends_on = [module.account]
}
```

`customer_id` is the same value as `workspace_id` on the `streamsec` provider.

Optional scans for secrets, AI/ML frameworks and databases are off by default. Turn them on with `scan_secrets`, `scan_ai_workloads` and `scan_databases`.

Data volumes attached to each instance are scanned along with its root volume, as in the console's deploy. An install from an earlier version scanned root volumes only; set `scan_data_volumes = false` to keep that. Volumes behind EKS persistent volumes are skipped unless `scan_kubernetes_volumes = true`.

Stopped instances aren't scanned. The `scan_stopped_vms` and `stopped_vm_scan_day` inputs are no longer used and will be removed in the next major version.

## Good to know

- **Networking.** By default the module creates a VPC with a NAT gateway (about $32/month per region), and the scanner runs with no public IP. To avoid the extra NAT gateway, use your own private subnets. They need a default route to a NAT gateway or similar egress, and the module checks this at plan time. If the subnets are created in the same apply, set `validate_subnet_egress = false`. Two options cost less: `scanner_public_ip = true` runs the tasks in the module's VPC with a public IP and no NAT gateway or fixed egress IP (the security group allows no inbound traffic), and with your own subnets `create_ebs_vpc_endpoint = true` adds an EBS endpoint that only the scanner uses, so snapshot reads skip your NAT gateway. To switch layouts, first apply `schedule_enabled = false` on its own and wait for running scans to finish: a running scan would lose its egress.
- **Egress IP.** The `nat_gateway_public_ip` output is the scanner's fixed outbound IP, if you need to allowlist it. There is none with `scanner_public_ip`.
- **Encrypted volumes.** Volumes encrypted with your own KMS keys are scanned by default. To limit which keys the scanner can use, set `kms_key_arns`.
- **Serverless only.** Set `scan_workload_only = true` to scan only Lambda functions and Fargate task images, without snapshotting EC2 volumes.
- **Scanner release.** The scanner runs the latest release by default. To stay on one release, set `scanner_version` to its tag, such as `v0.5.62`. It replaces the tag of `scanner_image`, so a mirrored image needs that tag in the mirror.
- **Uninstalling.** Set `schedule_enabled = false` and apply, wait for any running scan to finish, then run `terraform destroy`. The destroy tells Stream Security the region is uninstalled. If the account scans other accounts, turn that off first (see below).
- **One acknowledgement per account and region.** Stream Security keeps one install record for each account and region, and the module's apply and destroy write it. Two cases follow:
  - With `allow_cloudformation_coexistence = true` and the console's stack in the same region, whichever installed last owns the record. The module's apply clears the stack's fields from it, so the console shows the region as installed outside Stream Security. Destroying the owner marks the region uninstalled while the other one keeps scanning; destroying the other changes nothing.
  - To rename the module block, add a `moved` block. Without one, Terraform creates the new instance's acknowledgement and destroys the old one's in the same apply, in no fixed order, so the region can end up marked uninstalled.

## Scanning other accounts (hub and spoke)

The scanner in one account, the **hub**, can also scan other AWS accounts integrated with Stream Security, its **spokes**. It works in each spoke through an IAM role there, `StreamScannerSpokeRole`, and covers a spoke in the regions where the hub has a scanner: deploy this module in the hub for each region to scan. Every scanner deployed by this module from version 1.16.0 can be a hub.

Three pieces, each of which you can manage in Terraform or in the console:

| Piece | Terraform | Console |
| ----- | --------- | ------- |
| The hub's scanner, per region | this module | the CloudFormation scanner stack |
| Which accounts the hub scans | the `streamsec_aws_scanner_hub` resource | the console |
| Access in each spoke (IAM is global: once per account) | [`modules/volume-scanner-access`](../volume-scanner-access) | the CloudFormation access stack or StackSet |

They mix freely, with three rules:

- **One access role per spoke.** The access module and the console's access stack both create `StreamScannerSpokeRole`, so use one or the other in an account. The role trusts both kinds of hub: the console scanner's role names (`streamsec-scanner-*`) and this module's (`*streamsec-ebs-scanner-tf-*`). An access stack created before Terraform hubs were supported trusts only the console's scanner; update it from the console before a Terraform hub scans that account.
- **Choose a hub's accounts in one place.** `streamsec_aws_scanner_hub` puts its own list back at the next apply, undoing a change made in the console.
- **Make the hub before granting access.** Stream Security gives a hub its external id when it becomes one, and the access role is built from it. So deploy the hub's scanner, then set what it scans, then create the access in the spokes. To stop, go the other way: remove the access, turn the hub's coverage off, then destroy the scanner.

[`examples/volume-scanner-hub`](../../examples/volume-scanner-hub) does all three in Terraform for a hub and one spoke.

## Data stores (off by default)

`scan_data_stores = true` lets the scanner sample this account's S3 buckets, DynamoDB tables, RDS databases and, if chosen, Kinesis data streams in the region for sensitive data. It only reads:

- **Its own role.** The scanner reads data only in tasks that run as a data task role. The scanner's orchestrator, which plans scans and starts the other tasks, runs as a role of its own that only lists the chosen buckets (and their regions), tables and streams; volume tasks keep the task role, which can't start tasks. In other accounts, data is read through their `StreamScannerSpokeDataRole`, which only the data task role can assume.
- **S3 and DynamoDB** are read in place: list and get objects, describe and scan tables, and decrypt with your KMS keys only through those two services.
- **Kinesis data streams**, when `kinesis` is in `data_store_types`, are read in place from a recent window of up to four shards, with shard iterators only: no consumer is registered and no consumer's position moves. Records on your KMS keys are decrypted only through Kinesis.
- **RDS and Aurora** are read from a temporary copy. For each database, the scanner restores its latest automated snapshot into a new instance or cluster named `stream-scan-<9 characters>-<Unix time>` and tagged `streamsec:scanner-copy` = `true`. The scanner restores each copy without public access, into the module's DB subnet group and the copies' security group, which admits only the data tasks, and deletes unread any copy that comes back public. The scanner sets a random master password on it, held only in memory, samples its tables over SQL and deletes the copy after the read. The role can create, change and delete only instances and clusters with that name and tag, a form no database of yours should take; it changes no other database or snapshot. Each copy is billed as an RDS instance while it exists.
- **Store types.** `data_store_types`, by default `s3`, `dynamodb` and `rds`, limits what is read; add `kinesis` to read streams too: only the chosen types' permissions are granted, the copies' subnets, DB subnet group, security group and KMS key are created only with `rds`, and the DynamoDB endpoint only with `dynamodb`.
- **Leaving stores out.** Stream Security's data settings choose which stores are read, with Leave out and Scan only rules, and the scanner skips the rest without any IAM deny.
- **Exclusions.** `data_exclusions` is a hard IAM deny on top of those settings, for stores the scanner must never be able to read: names or wildcards (`*logs*`) match buckets, tables and databases, and streams when `kinesis` is chosen; an ARN matches that store; a 12-digit account ID matches everything in that account, including a spoke's data role. They are denied to the data task role in managed policies, so in the scanner's own account these stores show in Stream Security as not readable, not as left out. In an account it reaches through a spoke data role, only a 12-digit account ID applies: it denies that whole account. Names, wildcards and ARNs don't apply to spoke accounts. A wildcard denies listing a bucket rather than its objects, since an object ARN wildcard would also match keys in other buckets.
- **Network.** Data tasks get a security group of their own that allows only HTTPS out, plus DNS in your own VPC, which may use its own DNS servers, and with `rds` ports 3306 and 5432 to the copies' security group. In the module's VPC, a DynamoDB gateway endpoint keeps table scans off the NAT gateway, as the S3 endpoint does for S3; `scanner_public_ip` has no NAT, so it gets neither. In your own subnets the module adds no endpoint, and with `validate_subnet_egress` on the `data_stores_s3_route` output says whether they reach S3 through a gateway endpoint, which bills no data; another path, such as a NAT gateway, may be billed per GB.
- **Where copies go.** In the module's VPC, `rds` adds a second CIDR block, `scanner_db_cidr` (`10.255.1.0/27` by default), split into two private subnets in two availability zones with no internet route, and a DB subnet group over them. The VPC's existing subnets, NAT gateway and route tables stay as they are. In your own VPC, set `db_subnet_ids` to private subnets of `vpc_id` in two or more zones; without them, databases are listed but not read.
- **One DB subnet group per `resource_prefix`, account and region.** It is named `[<resource_prefix>-]streamsec-scanner-db-tf-<region>`, apart from the console stack's, so a second Terraform install with `rds` in the same region needs another `resource_prefix`.
- **Other accounts.** For a hub's spokes, set `scan_data_stores` and the same `data_store_types` in [`modules/volume-scanner-access`](../volume-scanner-access). A spoke copies a database's latest automated snapshot under this module's KMS key, `alias/[<resource_prefix>-]streamsec-scanner-db-copy-tf-<region>`, and shares the copy with this account only; the scanner restores it here as above, and both copies are deleted after the read. The key's policy lets roles named `StreamScannerSpokeDataRole` use it only through RDS in this region. Set `covered_accounts_org_id` to also require that they, and the shared copies the scanner restores, belong to your AWS organization; left null, the role name, RDS and the region are the only limits.

The scanner's acknowledgement tells Stream Security the data permissions are in place. It needs the `streamsec` provider 1.18.0 or later, which accepts `kinesis` among the store types and which the module now requires with or without data stores: run `terraform init -upgrade`.

## Many regions and accounts

From an organization's management account, or a delegated StackSets administrator, the console offers two StackSets:

- **The scanner StackSet** deploys the scanner stack to several regions of one account.
- **The access StackSet** creates the access role in the accounts the hub scans. For a hub that scans all accounts, that is every account in the OUs you give, including accounts that join them later.

The modules have no StackSet of their own. Instead, write one block per region for the scanner and one block per account for the access.

**Several regions.** Add an `aws` provider alias and a module block for each region, as in [Usage](#usage). Terraform can't give each `for_each` instance of a module its own provider, so the regions can't share one block. A hub covers its spokes only in the regions where it has a scanner.

**Several spokes.** IAM is global, so each spoke account gets one [`modules/volume-scanner-access`](../volume-scanner-access) block, with an `aws` provider that can manage IAM roles in that account. The snippet uses `OrganizationAccountAccessRole`, which the management account can assume. AWS Organizations creates that role in the accounts it creates, but not in invited accounts. It has full administrator access, so for routine runs prefer a role in each spoke that can manage only `role/StreamScannerSpokeRole` and its inline policy. Assume it from an automation account rather than the management account.

```hcl
provider "aws" {
  alias  = "spoke_111122223333"
  region = "us-east-1"
  assume_role {
    role_arn = "arn:aws:iam::111122223333:role/OrganizationAccountAccessRole"
  }
}

provider "aws" {
  alias  = "spoke_444455556666"
  region = "us-east-1"
  assume_role {
    role_arn = "arn:aws:iam::444455556666:role/OrganizationAccountAccessRole"
  }
}

data "streamsec_aws_account" "spoke" {
  for_each         = toset(["111122223333", "444455556666"])
  cloud_account_id = each.key
}

# The hub scans the selected accounts. With coverage = "all", leave out account_ids.
resource "streamsec_aws_scanner_hub" "this" {
  account_id  = data.streamsec_aws_account.hub.id
  coverage    = "selected"
  account_ids = [for a in data.streamsec_aws_account.spoke : a.id]

  # List every region's scanner block, so a destroy turns the hub off first.
  depends_on = [module.volume_scanner_us_east_1]
}

# The hub's id, known only once the hub is made, so the access blocks wait for it.
resource "terraform_data" "hub_account_id" {
  input = streamsec_aws_scanner_hub.this.account_id
}

module "scanner_access_111122223333" {
  source         = "streamsec-terraform/aws-account/streamsec//modules/volume-scanner-access"
  hub_account_id = terraform_data.hub_account_id.output
  providers = {
    aws = aws.spoke_111122223333
  }
}

module "scanner_access_444455556666" {
  source         = "streamsec-terraform/aws-account/streamsec//modules/volume-scanner-access"
  hub_account_id = terraform_data.hub_account_id.output
  providers = {
    aws = aws.spoke_444455556666
  }
}
```

`module.volume_scanner_us_east_1` is the hub's scanner, as in [Usage](#usage), and `data.streamsec_aws_account.hub` is its account, as in [`examples/volume-scanner-hub`](../../examples/volume-scanner-hub). Every spoke must already be integrated with Stream Security.

**Changing the hub.** Each access block takes the hub's id from `terraform_data.hub_account_id`, which waits for the hub only when it is made. A later change to the hub, for example an account added to `account_ids`, plans no change to the spokes' roles, policies or `streamsec_aws_scanner_access_ack`. Don't give the access blocks a `depends_on` on the hub: while the hub has changes it defers their lookups to apply, which with providers older than 1.14.1 replaces each acknowledgement.

**Accounts that join later.** Unlike the access StackSet, Terraform doesn't follow an OU. Add a provider and an access block for the new account and apply, for example from the pipeline that creates your accounts.

- With `coverage = "selected"`, also add the account to `account_ids`.
- With `coverage = "all"`, the hub covers a newly integrated account right away, unless the account has its own scanner in the region or another hub scans it. Until the role exists, though, the hub can't scan the account, and Stream Security shows it as having no access.

**Removing an account.** The access StackSet removes the role when an account leaves its OUs. In Terraform, do it in three applies, in the order the [access module](../volume-scanner-access/README.md#good-to-know) gives:

1. Stop the hub covering the account, and apply.
   - With `coverage = "selected"`, take the account out of `account_ids`.
   - With `coverage = "all"`, the hub covers every integrated account, so switch to `coverage = "selected"` and list the accounts to keep, or remove the account from Stream Security.
2. Delete its access block and apply.
3. Delete its provider block and apply.

Terraform needs the provider to destroy the role, so the provider block can't go in the same apply as the access block.

**Many accounts.** A provider block per account works for tens of accounts. Beyond that, you have two options:

- Run the access module from a separate configuration per account, with that account's credentials, for example one workspace per account.
- Keep the scanner and the hub in Terraform, and create the spokes' access with the console's access StackSet. The pieces mix freely, with [the rules above](#scanning-other-accounts-hub-and-spoke): each account gets only one access role. With `coverage = "selected"`, update the StackSet's stack from the console after each change to `account_ids`.

## Upgrading to 1.16.0

Version 1.16.0 makes the module match the console's scanner stack: a hub grant, Spot workers with a small orchestrator, and a stop for tasks that run past their deadline. It needs the `streamsec` provider 1.14.0 or later: run `terraform init -upgrade`. No input is added or removed. The plan shows:

- **`aws_ecs_task_definition.this` replaced.** It is now the orchestrator, at 512 CPU / 1024 MiB with Fargate's default storage, in the same family (`streamsec-ebs-scanner-tf`). The new revision is registered before the old one is deregistered.
- **`aws_ecs_task_definition.worker` created**, in the new family `streamsec-ebs-scanner-tf-worker`. `task_cpu`, `task_memory` and `ephemeral_storage_size_gib` now size the workers, with the same defaults as before. A worker's retry runs at the larger of its own size and 4096 CPU / 16384 MiB.
- **`aws_ecs_cluster_capacity_providers.this` created.** The cluster gains FARGATE and FARGATE_SPOT; it is not replaced.
- **`time_sleep.ecs_service_linked_role` created.** A 30-second wait before the capacity providers, once per cluster, so a first install in an account that never used ECS doesn't fail while the ECS service-linked role takes effect.
- **`streamsec_aws_volume_scanner_ack.this` created.** Stream Security records the region as installed outside the console and the account as able to scan others.
- **Updated in place:** the task role's policies (`AssumeSpokeAccessRoles`; the orchestrator's `RunTask` moves to the worker family; `OrchestratorStopStuckTasks`), the schedule's target and the initial-scan Lambda, which now start the new orchestrator revision. The initial scan does not run again.
- **Outputs:** `task_definition_arn` is now the orchestrator's; `task_definition_family_arn` keeps its value. `worker_task_definition_arn`, `worker_task_definition_family_arn` and `task_role_name` are new.

Apply outside the scan window (03:00 UTC by default). An orchestrator that started before the apply launches workers from its own family, which it is no longer allowed to run, so the rest of that scan waits for the next one. If you pin `scanner_image`, move it to a current release in the same change.

Two things the apply needs that it did not before:

- **An API token that can write.** The acknowledgement is a write to Stream Security, which refuses a read-only token with 403. Until now the module only read from Stream Security.
- **`ecs:PutClusterCapacityProviders`** for the role that runs Terraform, to add FARGATE_SPOT to the cluster. If it is missing, the apply fails at that step, the scanner keeps running and scanning, and its workers run on regular Fargate until a later apply succeeds.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.3 |
| <a name="requirement_archive"></a> [archive](#requirement\_archive) | >= 2.0 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | ~> 6.0 |
| <a name="requirement_streamsec"></a> [streamsec](#requirement\_streamsec) | >= 1.18.0 |
| <a name="requirement_time"></a> [time](#requirement\_time) | >= 0.11 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_archive"></a> [archive](#provider\_archive) | >= 2.0 |
| <a name="provider_aws"></a> [aws](#provider\_aws) | ~> 6.0 |
| <a name="provider_streamsec"></a> [streamsec](#provider\_streamsec) | >= 1.18.0 |
| <a name="provider_time"></a> [time](#provider\_time) | >= 0.11 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [aws_cloudwatch_event_rule.daily](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_event_rule) | resource |
| [aws_cloudwatch_event_target.daily](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_event_target) | resource |
| [aws_cloudwatch_log_group.initial_scan](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_cloudwatch_log_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_db_subnet_group.copies](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/db_subnet_group) | resource |
| [aws_ecs_cluster.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_cluster) | resource |
| [aws_ecs_cluster_capacity_providers.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_cluster_capacity_providers) | resource |
| [aws_ecs_task_definition.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_task_definition) | resource |
| [aws_ecs_task_definition.worker](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_task_definition) | resource |
| [aws_eip.nat](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/eip) | resource |
| [aws_iam_policy.data_exclusions](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_policy) | resource |
| [aws_iam_role.data_task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.events](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.execution](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.initial_scan](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.orchestrator](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.data_plan](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.data_stores](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.data_task_spokes](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.events](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.execution_secrets](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.initial_scan](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.orchestrator](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.orchestrator_scan](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy_attachment.data_exclusions](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_iam_role_policy_attachment.execution](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_iam_role_policy_attachment.initial_scan_basic](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_internet_gateway.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/internet_gateway) | resource |
| [aws_kms_alias.copies](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_alias) | resource |
| [aws_kms_key.copies](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_key) | resource |
| [aws_lambda_function.initial_scan](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_function) | resource |
| [aws_lambda_invocation.initial_scan](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_invocation) | resource |
| [aws_nat_gateway.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/nat_gateway) | resource |
| [aws_route.private_nat](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route) | resource |
| [aws_route.public_internet](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route) | resource |
| [aws_route_table.private](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route_table) | resource |
| [aws_route_table.public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route_table) | resource |
| [aws_route_table_association.private](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route_table_association) | resource |
| [aws_route_table_association.public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route_table_association) | resource |
| [aws_secretsmanager_secret.collection_token](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret) | resource |
| [aws_secretsmanager_secret_version.collection_token](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret_version) | resource |
| [aws_security_group.copies](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_security_group.data](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_security_group.endpoints](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_security_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_subnet.db](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/subnet) | resource |
| [aws_subnet.private](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/subnet) | resource |
| [aws_subnet.public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/subnet) | resource |
| [aws_vpc.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc) | resource |
| [aws_vpc_endpoint.dynamodb](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_endpoint) | resource |
| [aws_vpc_endpoint.ebs](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_endpoint) | resource |
| [aws_vpc_endpoint.ebs_byo](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_endpoint) | resource |
| [aws_vpc_endpoint.s3](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_endpoint) | resource |
| [aws_vpc_ipv4_cidr_block_association.db](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_ipv4_cidr_block_association) | resource |
| [aws_vpc_security_group_egress_rule.all](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.data_copies](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.data_dns](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.data_https](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.copies](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.endpoints_https](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [streamsec_aws_volume_scanner_ack.this](https://registry.terraform.io/providers/streamsec-terraform/streamsec/latest/docs/resources/aws_volume_scanner_ack) | resource |
| [time_sleep.ecs_service_linked_role](https://registry.terraform.io/providers/hashicorp/time/latest/docs/resources/sleep) | resource |
| [archive_file.initial_scan](https://registry.terraform.io/providers/hashicorp/archive/latest/docs/data-sources/file) | data source |
| [aws_availability_zones.available](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/availability_zones) | data source |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_ecs_clusters.existing](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ecs_clusters) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_prefix_list.s3](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/prefix_list) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |
| [aws_route_table.byo_explicit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/route_table) | data source |
| [aws_route_table.byo_main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/route_table) | data source |
| [aws_route_tables.byo_explicit](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/route_tables) | data source |
| [aws_route_tables.byo_s3_route](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/route_tables) | data source |
| [aws_subnet.byo](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/subnet) | data source |
| [aws_subnet.db](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/subnet) | data source |
| [aws_vpc.byo](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/vpc) | data source |
| [aws_vpc_endpoint_service.dynamodb](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/vpc_endpoint_service) | data source |
| [aws_vpc_endpoint_service.ebs](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/vpc_endpoint_service) | data source |
| [aws_vpc_endpoint_service.s3](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/vpc_endpoint_service) | data source |
| [streamsec_aws_account.this](https://registry.terraform.io/providers/streamsec-terraform/streamsec/latest/docs/data-sources/aws_account) | data source |
| [streamsec_host.this](https://registry.terraform.io/providers/streamsec-terraform/streamsec/latest/docs/data-sources/host) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_allow_cloudformation_coexistence"></a> [allow\_cloudformation\_coexistence](#input\_allow\_cloudformation\_coexistence) | Allow deploying alongside another scanner in the same region. Off by default: two scanners scan every volume twice and delete each other's snapshots. | `bool` | `false` | no |
| <a name="input_collection_token_secret_name"></a> [collection\_token\_secret\_name](#input\_collection\_token\_secret\_name) | Prefix for the Secrets Manager secret holding the collection token. Region and a unique suffix are appended. | `string` | `"streamsec-scanner-collection-token"` | no |
| <a name="input_covered_accounts_org_id"></a> [covered\_accounts\_org\_id](#input\_covered\_accounts\_org\_id) | With scan\_data\_stores and rds: the AWS Organizations ID (o-...) of the accounts this scanner covers. When set, only their data roles in that organization may use the copy key, and the scanner restores shared copies only from accounts in it. Null allows any account's StreamScannerSpokeDataRole, only through RDS in this region. | `string` | `null` | no |
| <a name="input_create_ebs_vpc_endpoint"></a> [create\_ebs\_vpc\_endpoint](#input\_create\_ebs\_vpc\_endpoint) | Create the EBS Direct API interface endpoint so snapshot block reads bypass the NAT Gateway, which is the bulk of the scanner's egress. On by default when the module creates the VPC with a NAT Gateway. With create\_scanner\_vpc = false, true adds one to your VPC without private DNS, which only the scanner uses. With validate\_subnet\_egress = false it goes in the first subnet, whose zone must offer it. | `bool` | `null` | no |
| <a name="input_create_scanner_vpc"></a> [create\_scanner\_vpc](#input\_create\_scanner\_vpc) | Create a dedicated VPC, subnets, Internet Gateway and NAT Gateway for the scanner. False to use your own private subnets. | `bool` | `true` | no |
| <a name="input_customer_id"></a> [customer\_id](#input\_customer\_id) | Stream Security workspace id — the same value as the provider's workspace\_id. A wrong value is silent: SBOMs are dropped by ingest and the region still looks healthy. | `string` | `null` | no |
| <a name="input_data_exclusions"></a> [data\_exclusions](#input\_data\_exclusions) | With scan\_data\_stores: buckets, tables, databases and, with kinesis, streams never to read, by name, wildcard (* or ?), 12-digit account ID or ARN. A hard deny on the data task role in IAM, on top of Stream Security's data settings, so these stores show as not readable there; a wildcard bucket's objects are left to the bucket deny. At most 40, each up to 128 characters. | `list(string)` | `[]` | no |
| <a name="input_data_store_types"></a> [data\_store\_types](#input\_data\_store\_types) | With scan\_data\_stores: the store types to read, of s3, dynamodb, rds and kinesis (not in the default). Only their permissions are granted; the copies' subnets, DB subnet group and security group are created only with rds, and the DynamoDB endpoint only with dynamodb. | `set(string)` | <pre>[<br/>  "s3",<br/>  "dynamodb",<br/>  "rds"<br/>]</pre> | no |
| <a name="input_db_subnet_ids"></a> [db\_subnet\_ids](#input\_db\_subnet\_ids) | With scan\_data\_stores, rds in data\_store\_types and create\_scanner\_vpc = false: private subnets of vpc\_id in two or more availability zones, for the scanner's temporary database copies. They need no internet route. Empty means databases are listed but not read. | `list(string)` | `[]` | no |
| <a name="input_ephemeral_storage_size_gib"></a> [ephemeral\_storage\_size\_gib](#input\_ephemeral\_storage\_size\_gib) | Ephemeral storage in GiB of a worker task, for the scanner's disk cache. Minimum 21. | `number` | `50` | no |
| <a name="input_kms_key_arns"></a> [kms\_key\_arns](#input\_kms\_key\_arns) | KMS keys the scanner may use for encrypted volumes. Narrow from ["*"] if you can enumerate your EBS keys. | `list(string)` | <pre>[<br/>  "*"<br/>]</pre> | no |
| <a name="input_log_retention_days"></a> [log\_retention\_days](#input\_log\_retention\_days) | Retention in days for the scanner log groups. Must be a CloudWatch retention value, or 0 to keep forever. | `number` | `30` | no |
| <a name="input_max_concurrent_shards"></a> [max\_concurrent\_shards](#input\_max\_concurrent\_shards) | Maximum child scanner tasks in flight at once. Each consumes one subnet IP address. | `number` | `10` | no |
| <a name="input_resource_prefix"></a> [resource\_prefix](#input\_resource\_prefix) | Prefix for all created resource names. Max 9 characters, letters/digits/hyphens — IAM role names consume the rest of the 64-char limit. | `string` | `""` | no |
| <a name="input_scan_ai_workloads"></a> [scan\_ai\_workloads](#input\_scan\_ai\_workloads) | Detect AI/ML framework installs and surface them as workload metadata. | `bool` | `false` | no |
| <a name="input_scan_data_stores"></a> [scan\_data\_stores](#input\_scan\_data\_stores) | Sample S3 buckets, DynamoDB tables, RDS databases and, if chosen, Kinesis data streams for sensitive data, read only. A stream is read from a recent window without moving any consumer's position. A database is read from a temporary private copy restored from its latest automated snapshot, deleted after the read. Adds a data task role with a data policy, an orchestrator role, a security group for data tasks, and, as data\_store\_types chooses, a DB subnet group and security group for the copies (rds) and a DynamoDB gateway endpoint in the module's VPC with a NAT (dynamodb). | `bool` | `false` | no |
| <a name="input_scan_data_volumes"></a> [scan\_data\_volumes](#input\_scan\_data\_volumes) | Scan each instance's attached data volumes as well as its root volume. Each one is also snapshotted, and large volumes add scan time. EKS persistent volumes are skipped unless scan\_kubernetes\_volumes is true. | `bool` | `true` | no |
| <a name="input_scan_databases"></a> [scan\_databases](#input\_scan\_databases) | Detect installed databases from their on-disk signatures. Adds a filesystem walk per instance. | `bool` | `false` | no |
| <a name="input_scan_encrypted_volumes"></a> [scan\_encrypted\_volumes](#input\_scan\_encrypted\_volumes) | Grant the KMS permissions needed to read snapshots of encrypted volumes. Off means those instances report no findings, with no error anywhere. | `bool` | `true` | no |
| <a name="input_scan_images_at_rest"></a> [scan\_images\_at\_rest](#input\_scan\_images\_at\_rest) | Lets the scanner read any EBS snapshot this account can access, not only the ones it creates, so it can scan the disks of your AMIs. That includes your backup snapshots (AWS Backup, Data Lifecycle Manager and manual ones). It changes or deletes only snapshots carrying its own tag, Purpose=ebs-package-collector. False keeps it to those, and AMIs aren't scanned. | `bool` | `true` | no |
| <a name="input_scan_kubernetes_volumes"></a> [scan\_kubernetes\_volumes](#input\_scan\_kubernetes\_volumes) | Also scan the EBS volumes that back EKS persistent volumes, which the data-volume scan skips otherwise. | `bool` | `false` | no |
| <a name="input_scan_language_packages"></a> [scan\_language\_packages](#input\_scan\_language\_packages) | Detect language-level packages on disk (Python, Node, Ruby, Go, Rust, Java). The only toggle on by default. | `bool` | `true` | no |
| <a name="input_scan_secrets"></a> [scan\_secrets](#input\_scan\_secrets) | Detect secrets and credentials on disk. Significantly increases scan duration. | `bool` | `false` | no |
| <a name="input_scan_stopped_vms"></a> [scan\_stopped\_vms](#input\_scan\_stopped\_vms) | No longer used: the scanner scans running instances only. Kept so existing configurations still plan; it will be removed in the next major version. | `bool` | `false` | no |
| <a name="input_scan_workload_only"></a> [scan\_workload\_only](#input\_scan\_workload\_only) | Scan only the workloads in workload\_kinds and skip EC2 instance disks: no snapshots, no volume reads. Containers on EC2-launch-type ECS are then not scanned. Requires a non-empty workload\_kinds. | `bool` | `false` | no |
| <a name="input_scanner_db_cidr"></a> [scanner\_db\_cidr](#input\_scanner\_db\_cidr) | With scan\_data\_stores, rds in data\_store\_types and create\_scanner\_vpc: a second CIDR for the scanner VPC, split in half into two private subnets in two availability zones for the scanner's temporary database copies. Must not overlap scanner\_vpc\_cidr. | `string` | `"10.255.1.0/27"` | no |
| <a name="input_scanner_image"></a> [scanner\_image](#input\_scanner\_image) | ECR image URI for the scanner. Not reachable from aws-cn — mirror it and override there. | `string` | `"public.ecr.aws/stream-security/volume-scanner:latest"` | no |
| <a name="input_scanner_public_ip"></a> [scanner\_public\_ip](#input\_scanner\_public\_ip) | With create\_scanner\_vpc, run the scanner tasks in the public subnet with a public IP, with no NAT Gateway, Elastic IP, private subnet or VPC endpoints. Costs less, but the tasks get public IPs (behind an egress-only security group) and there is no stable egress IP to allowlist. Needs a scanner image that gives its worker tasks a public IP (COLLECTOR\_ECS\_ASSIGN\_PUBLIC\_IP); with an older one the workers cannot reach anything. Its subnet takes the zone the NAT layout would, from the EBS endpoint service; create\_ebs\_vpc\_endpoint = false skips that lookup on a fresh install. | `bool` | `false` | no |
| <a name="input_scanner_version"></a> [scanner\_version](#input\_scanner\_version) | Scanner release to run: latest (the default) runs scanner\_image as given; a release tag such as v0.5.62 replaces its tag or digest, keeping its registry and repository. | `string` | `"latest"` | no |
| <a name="input_scanner_vpc_cidr"></a> [scanner\_vpc\_cidr](#input\_scanner\_vpc\_cidr) | CIDR for the scanner VPC. Split in half: public for the NAT Gateway, private for the tasks; with scanner\_public\_ip, the tasks use the public half. | `string` | `"10.255.0.0/24"` | no |
| <a name="input_schedule_enabled"></a> [schedule\_enabled](#input\_schedule\_enabled) | Enable the daily scan schedule. Set false to pause scanning — before a destroy, during an incident, or for a maintenance window. | `bool` | `true` | no |
| <a name="input_schedule_expression"></a> [schedule\_expression](#input\_schedule\_expression) | EventBridge schedule for the scan, daily by default. Must be a six-field cron expression; rate(...) is rejected. | `string` | `"cron(0 3 * * ? *)"` | no |
| <a name="input_secret_recovery_window_days"></a> [secret\_recovery\_window\_days](#input\_secret\_recovery\_window\_days) | Days Secrets Manager waits before deleting the secret. 0, or 7-30. | `number` | `30` | no |
| <a name="input_shard_size"></a> [shard\_size](#input\_shard\_size) | Instances per child task. Lower means more parallelism; higher means fewer, longer-running children. | `number` | `100` | no |
| <a name="input_stopped_vm_scan_day"></a> [stopped\_vm\_scan\_day](#input\_stopped\_vm\_scan\_day) | No longer used: the scanner scans running instances only. Kept so existing configurations still plan; it will be removed in the next major version. | `string` | `"Sunday"` | no |
| <a name="input_subnet_ids"></a> [subnet\_ids](#input\_subnet\_ids) | Existing private subnets for the scanner tasks, required when create\_scanner\_vpc is false. Set create\_ebs\_vpc\_endpoint = true to keep block reads off your NAT Gateway. | `list(string)` | `[]` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | A map of global tags to add to all created resources | `map(string)` | `{}` | no |
| <a name="input_task_cpu"></a> [task\_cpu](#input\_task\_cpu) | Fargate CPU units of a worker task (instance shards and the workload scan). One of 256, 512, 1024, 2048, 4096, 8192, 16384. The orchestrator is fixed at 512. | `string` | `"4096"` | no |
| <a name="input_task_memory"></a> [task\_memory](#input\_task\_memory) | Fargate memory in MiB of a worker task. Must be valid for the chosen task\_cpu. The orchestrator is fixed at 1024; a worker's retry runs at the larger of this size and 4096 CPU / 16384 MiB. | `string` | `"16384"` | no |
| <a name="input_tenant_name"></a> [tenant\_name](#input\_tenant\_name) | Stream Security tenant name. Defaults to the first DNS label of the provider host; set it explicitly behind a shared endpoint, custom CNAME or PrivateLink DNS. | `string` | `null` | no |
| <a name="input_trigger_initial_scan"></a> [trigger\_initial\_scan](#input\_trigger\_initial\_scan) | Run one immediate scan at apply time. Failures are swallowed; the daily schedule is the fallback. | `bool` | `true` | no |
| <a name="input_validate_subnet_egress"></a> [validate\_subnet\_egress](#input\_validate\_subnet\_egress) | Check supplied subnets for egress, VPC membership, zone and capacity. Set false when the subnet list length is unknown at plan; that disables all of those checks. | `bool` | `true` | no |
| <a name="input_vpc_id"></a> [vpc\_id](#input\_vpc\_id) | VPC for the scanner tasks, required when create\_scanner\_vpc is false. Used for egress only; the scan covers the whole region regardless. | `string` | `null` | no |
| <a name="input_workload_kinds"></a> [workload\_kinds](#input\_workload\_kinds) | Workloads to scan besides EC2: "lambda", "ecs", "lambda,ecs", or "" to disable. Also gates the matching IAM grants. | `string` | `"lambda,ecs"` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_cluster_arn"></a> [cluster\_arn](#output\_cluster\_arn) | ARN of the ECS cluster running the scanner tasks |
| <a name="output_collection_token_secret_arn"></a> [collection\_token\_secret\_arn](#output\_collection\_token\_secret\_arn) | ARN of the Secrets Manager secret holding the scanner's collection token |
| <a name="output_collection_token_secret_name"></a> [collection\_token\_secret\_name](#output\_collection\_token\_secret\_name) | Name of the Secrets Manager secret holding the scanner's collection token. Carries a generated suffix, so read it from here rather than reconstructing it. |
| <a name="output_data_stores_s3_route"></a> [data\_stores\_s3\_route](#output\_data\_stores\_s3\_route) | With scan\_data\_stores (s3) in your own subnets and validate\_subnet\_egress on: whether they reach S3 through a gateway endpoint, which bills no data; another path may be billed per GB. Null otherwise. |
| <a name="output_log_group_name"></a> [log\_group\_name](#output\_log\_group\_name) | CloudWatch log group receiving the scanner container logs |
| <a name="output_nat_gateway_public_ip"></a> [nat\_gateway\_public\_ip](#output\_nat\_gateway\_public\_ip) | Stable egress IP of the scanner's NAT Gateway, for allowlisting in upstream firewalls. Null when create\_scanner\_vpc is false, since egress is then through infrastructure this module does not own, and with scanner\_public\_ip, which has no NAT. |
| <a name="output_scanner_subnet_ids"></a> [scanner\_subnet\_ids](#output\_scanner\_subnet\_ids) | Subnets the scanner Fargate tasks run in |
| <a name="output_scanner_vpc_id"></a> [scanner\_vpc\_id](#output\_scanner\_vpc\_id) | ID of the VPC the scanner runs in — the one this module created, or the vpc\_id that was supplied |
| <a name="output_security_group_id"></a> [security\_group\_id](#output\_security\_group\_id) | ID of the scanner's egress-only security group |
| <a name="output_task_definition_arn"></a> [task\_definition\_arn](#output\_task\_definition\_arn) | ARN of the orchestrator task definition (current revision) — the one the schedule and the initial scan start |
| <a name="output_task_definition_family_arn"></a> [task\_definition\_family\_arn](#output\_task\_definition\_family\_arn) | Revision-less family ARN of the orchestrator task definition |
| <a name="output_task_role_arn"></a> [task\_role\_arn](#output\_task\_role\_arn) | ARN of the IAM role the scanner task assumes |
| <a name="output_task_role_name"></a> [task\_role\_name](#output\_task\_role\_name) | Name of the IAM role the scanner task assumes. Accounts this scanner scans trust it by this name |
| <a name="output_worker_task_definition_arn"></a> [worker\_task\_definition\_arn](#output\_worker\_task\_definition\_arn) | ARN of the worker task definition (current revision), which runs the instance shards and the workload scan |
| <a name="output_worker_task_definition_family_arn"></a> [worker\_task\_definition\_family\_arn](#output\_worker\_task\_definition\_family\_arn) | Revision-less family ARN of the worker task definition — what the orchestrator uses to launch workers on the current ACTIVE revision |
<!-- END_TF_DOCS -->
