# NOTE: `terraform test` on this file needs Terraform >= 1.7 (mock_provider),
# stricter than the module's own required_version. Plan/apply is unaffected.

# Mocks as in access.tftest.hcl.
mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::444455556666:role/StreamScannerSpokeRole" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "444455556666" }
  }
  # The rest serve the runs of ../volume-scanner, the hub this role trusts.
  mock_data "aws_region" {
    defaults = { region = "eu-west-1" }
  }
  mock_data "aws_ecs_clusters" {
    defaults = { cluster_arns = [] }
  }
  mock_data "aws_vpc_endpoint_service" {
    defaults = {
      service_name       = "com.amazonaws.eu-west-1.resolved"
      availability_zones = ["eu-west-1a"]
    }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["eu-west-1a"] }
  }
}

mock_provider "streamsec" {
  mock_data "streamsec_aws_scanner_hub_access" {
    defaults = {
      hub_cloud_account_id       = "111122223333"
      role_name                  = "StreamScannerSpokeRole"
      external_id                = "EXTID123"
      trusted_role_name_patterns = ["streamsec-scanner-*", "*streamsec-ebs-scanner-tf-*"]
    }
  }
  mock_data "streamsec_host" {
    defaults = { url = "https://acme.streamsec.io" }
  }
  mock_data "streamsec_aws_account" {
    defaults = {
      id                         = "stream-hub-1"
      cloud_account_id           = "111122223333"
      streamsec_collection_token = "collection-token"
    }
  }
}

variables {
  hub_account_id = "stream-hub-1"
}

run "data_stores_are_off_by_default" {
  command = plan

  assert {
    condition     = length(aws_iam_role_policy.data_stores) == 0 && length(aws_iam_role.data) == 0
    error_message = "With scan_data_stores unset, nothing of the data-store scan may be created."
  }

  assert {
    condition     = streamsec_aws_scanner_access_ack.this.scan_data_stores == null && streamsec_aws_scanner_access_ack.this.data_store_types == null
    error_message = "With scan_data_stores unset, the acknowledgement must carry no data role, as before."
  }
}

# apply: the role's id, which the policy names, is known only then.
run "data_stores_on" {
  command = apply

  variables {
    scan_data_stores = true
  }

  assert {
    condition     = streamsec_aws_scanner_access_ack.this.scan_data_stores == true && streamsec_aws_scanner_access_ack.this.data_store_types == toset(["s3", "dynamodb", "rds"])
    error_message = "By default the acknowledgement must report the data role with all three types."
  }

  assert {
    condition     = aws_iam_role_policy.data_stores[0].role == aws_iam_role.data[0].id && aws_iam_role.data[0].name == "StreamScannerSpokeDataRole"
    error_message = "The data policy goes on the spoke's data role, not on the role the hub's other tasks assume."
  }

  # Only the hub's data task role, with the hub's external id.
  assert {
    condition = jsonencode(jsondecode(aws_iam_role.data[0].assume_role_policy).Statement[0]) == jsonencode({
      Action = "sts:AssumeRole"
      Condition = {
        StringEquals = { "sts:ExternalId" = "EXTID123" }
        StringLike = { "aws:PrincipalArn" = [
          "arn:aws:iam::111122223333:role/streamsec-scanner-data-*",
          "arn:aws:iam::111122223333:role/*streamsec-ebs-scanner-tf-*-data-task-role",
        ] }
      }
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::111122223333:root" }
    })
    error_message = "The data role must trust only the hub's data task role names, with the hub's external id."
  }

  # The hub's reads (../volume-scanner/tests/data_stores.tftest.hcl), for every Region; databases are copied for the hub.
  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => [statement.Effect, statement.Action, statement.Resource]
      }) == jsonencode({
      DataStoresList = ["Allow", [
        "s3:ListAllMyBuckets", "dynamodb:ListTables", "rds:DescribeDBInstances", "rds:DescribeDBClusters",
        "rds:DescribeDBSnapshots", "rds:DescribeDBClusterSnapshots", "rds:ListTagsForResource",
      ], "*"]
      S3Read = ["Allow", [
        "s3:GetBucketLocation", "s3:GetBucketRequestPayment", "s3:GetBucketTagging",
        "s3:GetInventoryConfiguration", "s3:ListBucket", "s3:GetObject",
      ], ["arn:aws:s3:::*", "arn:aws:s3:::*/*"]]
      DynamoDBRead      = ["Allow", ["dynamodb:DescribeTable", "dynamodb:ListTagsOfResource", "dynamodb:Scan"], "arn:aws:dynamodb:*:444455556666:table/*"]
      DecryptDataStores = ["Allow", "kms:Decrypt", "*"]
      CopyFromSources = ["Allow", ["rds:CopyDBSnapshot", "rds:CopyDBClusterSnapshot"], [
        "arn:aws:rds:*:444455556666:snapshot:rds:*",
        "arn:aws:rds:*:444455556666:cluster-snapshot:rds:*",
      ]]
      CopyToOwnCopies = ["Allow", ["rds:CopyDBSnapshot", "rds:CopyDBClusterSnapshot", "rds:AddTagsToResource"], [
        "arn:aws:rds:*:444455556666:snapshot:stream-scan-?????????-??????????",
        "arn:aws:rds:*:444455556666:cluster-snapshot:stream-scan-?????????-??????????",
      ]]
      ShareAndDeleteCopies = ["Allow", [
        "rds:ModifyDBSnapshotAttribute", "rds:ModifyDBClusterSnapshotAttribute", "rds:DeleteDBSnapshot", "rds:DeleteDBClusterSnapshot",
        ], [
        "arn:aws:rds:*:444455556666:snapshot:stream-scan-?????????-??????????",
        "arn:aws:rds:*:444455556666:cluster-snapshot:stream-scan-?????????-??????????",
      ]]
      CheckCopiesSharing = ["Allow", ["rds:DescribeDBSnapshotAttributes", "rds:DescribeDBClusterSnapshotAttributes"], [
        "arn:aws:rds:*:444455556666:snapshot:stream-scan-?????????-??????????",
        "arn:aws:rds:*:444455556666:cluster-snapshot:stream-scan-?????????-??????????",
      ]]
      CopyKeyUse = ["Allow", ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"], [
        "arn:aws:kms:*:444455556666:key/*", "arn:aws:kms:*:111122223333:key/*",
      ]]
      CopyKeyGrant = ["Allow", "kms:CreateGrant", ["arn:aws:kms:*:444455556666:key/*", "arn:aws:kms:*:111122223333:key/*"]]
    })
    error_message = "The spoke data policy changed."
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => statement.Condition
      if !contains(["DataStoresList", "DynamoDBRead", "CopyFromSources", "CheckCopiesSharing"], statement.Sid)
      }) == jsonencode({
      S3Read            = { StringEquals = { "s3:ResourceAccount" = "444455556666" } }
      DecryptDataStores = { StringLike = { "kms:ViaService" = ["s3.*.amazonaws.com", "dynamodb.*.amazonaws.com"] } }
      CopyToOwnCopies = {
        StringEquals                = { "aws:RequestTag/streamsec:scanner-copy" = "true" }
        "ForAllValues:StringEquals" = { "aws:TagKeys" = ["streamsec:scanner-copy", "streamsec:scanner-source"] }
      }
      ShareAndDeleteCopies = { StringEquals = { "aws:ResourceTag/streamsec:scanner-copy" = "true" } }
      CopyKeyUse           = { StringLike = { "kms:ViaService" = "rds.*.amazonaws.com" } }
      CopyKeyGrant = {
        StringLike = { "kms:ViaService" = "rds.*.amazonaws.com" }
        Bool       = { "kms:GrantIsForAWSResource" = "true" }
      }
    })
    error_message = "This account's buckets only, keys only through S3, DynamoDB and RDS, copies tagged as the scanner's with no other tag, only such copies shared or deleted, and keys only of this account and the hub's."
  }

  # Spoke databases are copied only: the scanner's own snapshot copies are the only RDS resources it may change or delete.
  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      alltrue([for r in flatten([s.Resource]) : strcontains(r, ":snapshot:stream-scan-") || strcontains(r, ":cluster-snapshot:stream-scan-")])
      if s.Effect == "Allow" && anytrue([for a in flatten([s.Action]) : startswith(a, "rds:Modify") || startswith(a, "rds:Delete") || a == "rds:AddTagsToResource"])
    ])
    error_message = "The spoke data role may change, tag or delete only the scanner's snapshot copies."
  }

  assert {
    condition = alltrue([
      for action in flatten([
        for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement : s.Action if s.Effect == "Allow"
        ]) : !startswith(action, "rds:") || startswith(action, "rds:Describe") || contains([
        "rds:ListTagsForResource", "rds:CopyDBSnapshot", "rds:CopyDBClusterSnapshot", "rds:AddTagsToResource",
        "rds:ModifyDBSnapshotAttribute", "rds:ModifyDBClusterSnapshotAttribute", "rds:DeleteDBSnapshot", "rds:DeleteDBClusterSnapshot",
      ], action)
    ])
    error_message = "The spoke data role may not restore, change or delete a database, or act on any other RDS resource."
  }
}

# data_store_types: only the chosen types' grants.
run "without_rds_no_database_grants" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = ["s3"]
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => [statement.Action, try(statement.Condition.StringLike["kms:ViaService"], null)]
      }) == jsonencode({
      DataStoresList = [["s3:ListAllMyBuckets"], null]
      S3Read = [[
        "s3:GetBucketLocation", "s3:GetBucketRequestPayment", "s3:GetBucketTagging",
        "s3:GetInventoryConfiguration", "s3:ListBucket", "s3:GetObject",
      ], null]
      DecryptDataStores = ["kms:Decrypt", ["s3.*.amazonaws.com"]]
    })
    error_message = "With s3 alone, the spoke data policy may grant nothing for tables or databases."
  }

  assert {
    condition     = streamsec_aws_scanner_access_ack.this.scan_data_stores == true && streamsec_aws_scanner_access_ack.this.data_store_types == toset(["s3"])
    error_message = "The acknowledgement must report the data role with only the chosen types."
  }
}

run "kinesis_reads_this_accounts_streams_only" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = ["kinesis"]
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => [statement.Action, statement.Resource, try(statement.Condition.StringLike["kms:ViaService"], null)]
      }) == jsonencode({
      DataStoresList = [["kinesis:ListStreams"], "*", null]
      KinesisRead = [
        ["kinesis:DescribeStreamSummary", "kinesis:ListTagsForStream", "kinesis:ListShards", "kinesis:GetShardIterator", "kinesis:GetRecords"],
        "arn:aws:kinesis:*:444455556666:stream/*", null,
      ]
      DecryptDataStores = ["kms:Decrypt", "*", ["kinesis.*.amazonaws.com"]]
    })
    error_message = "With kinesis alone, the spoke data policy may list and read this account's streams, decrypt only through Kinesis, and grant nothing else."
  }

  assert {
    condition     = streamsec_aws_scanner_access_ack.this.data_store_types == toset(["kinesis"])
    error_message = "The acknowledgement must report kinesis when it is chosen."
  }
}

run "the_default_types_grant_no_streams" {
  command = plan

  variables {
    scan_data_stores = true
  }

  assert {
    condition     = !strcontains(aws_iam_role_policy.data_stores[0].policy, "kinesis")
    error_message = "Kinesis is read only when chosen, so a default install's policy stays as it was."
  }
}

run "rds_only_reads_no_buckets_or_tables" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = ["rds"]
  }

  assert {
    condition = alltrue([
      [for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement : s.Sid] == [
        "DataStoresList", "CopyFromSources", "CopyToOwnCopies", "ShareAndDeleteCopies", "CheckCopiesSharing", "CopyKeyUse", "CopyKeyGrant",
      ],
      !strcontains(aws_iam_role_policy.data_stores[0].policy, "s3:"),
      !strcontains(aws_iam_role_policy.data_stores[0].policy, "dynamodb:"),
      !strcontains(aws_iam_role_policy.data_stores[0].policy, "s3."),
    ])
    error_message = "With rds alone, the spoke copies databases' snapshots and grants no bucket or table use, nor key use outside RDS."
  }
}

# aws-cn endpoints end .amazonaws.com.cn.
run "rds_key_use_follows_the_partition" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = ["rds"]
  }

  override_data {
    target = data.aws_partition.current
    values = { partition = "aws-cn" }
  }

  assert {
    condition = jsonencode([
      for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement : s.Condition.StringLike["kms:ViaService"] if startswith(s.Sid, "CopyKey")
    ]) == jsonencode(["rds.*.amazonaws.com.cn", "rds.*.amazonaws.com.cn"])
    error_message = "In aws-cn, keys are used through RDS's .amazonaws.com.cn endpoints."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement[1].Resource[0] == "arn:aws-cn:rds:*:444455556666:snapshot:rds:*"
    error_message = "Snapshot ARNs follow the partition."
  }
}

run "a_bad_store_type_is_refused" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = ["S3"]
  }

  expect_failures = [var.data_store_types]
}

# With the hub still to be made, the data role and policy must still plan.
run "plans_with_a_hub_made_in_the_same_apply" {
  command = plan

  module {
    source = "./tests/new_hub"
  }

  assert {
    condition     = module.access.role_name == "StreamScannerSpokeRole"
    error_message = "Plans while the hub is still to be made."
  }
}
