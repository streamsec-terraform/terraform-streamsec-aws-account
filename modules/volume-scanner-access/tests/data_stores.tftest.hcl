# NOTE: `terraform test` on this file needs Terraform >= 1.7 (mock_provider),
# stricter than the module's own required_version. Plan/apply is unaffected.

# Mocks as in access.tftest.hcl, plus the export set's ARNs.
mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::444455556666:role/StreamScannerSpokeRole" }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn    = "arn:aws:kms:eu-west-1:444455556666:key/export"
      key_id = "export"
    }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::streamsec-spoke-data-export-444455556666-eu-west-1" }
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
    condition     = length(module.data_export) == 0 && length(aws_iam_role_policy.data_stores) == 0 && length(aws_iam_role.data) == 0
    error_message = "With scan_data_stores unset, nothing of the data-store scan may be created."
  }

  assert {
    condition     = streamsec_aws_scanner_access_ack.this.scan_data_stores == null && streamsec_aws_scanner_access_ack.this.data_store_types == null
    error_message = "With scan_data_stores unset, the acknowledgement must carry no data role, as before."
  }
}

# apply: the role's id, which the policy names, is known only then.
run "data_stores_on_export_in_the_providers_region" {
  command = apply

  variables {
    scan_data_stores = true
  }

  assert {
    condition     = keys(module.data_export) == ["eu-west-1"]
    error_message = "With no data_export_regions, the export set goes in the provider's Region."
  }

  assert {
    condition     = streamsec_aws_scanner_access_ack.this.scan_data_stores == true && streamsec_aws_scanner_access_ack.this.data_store_types == toset(["s3", "dynamodb", "rds"])
    error_message = "By default the acknowledgement must report the data role with all three types."
  }

  assert {
    condition     = module.data_export["eu-west-1"].bucket_name == "streamsec-spoke-data-export-444455556666-eu-west-1"
    error_message = "The export bucket must have the spoke name the scanner looks for."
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

  # The hub's statements (../volume-scanner/tests/data_stores.tftest.hcl), for every Region.
  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => [statement.Effect, statement.Action, statement.Resource]
      }) == jsonencode({
      DataStoresList = ["Allow", [
        "s3:ListAllMyBuckets", "dynamodb:ListTables", "rds:DescribeDBInstances", "rds:DescribeDBClusters",
        "rds:DescribeDBSnapshots", "rds:DescribeDBClusterSnapshots", "rds:DescribeExportTasks", "rds:ListTagsForResource",
      ], "*"]
      S3Read = ["Allow", [
        "s3:GetBucketLocation", "s3:GetBucketRequestPayment", "s3:GetBucketTagging",
        "s3:GetInventoryConfiguration", "s3:ListBucket", "s3:GetObject",
      ], ["arn:aws:s3:::*", "arn:aws:s3:::*/*"]]
      DynamoDBRead      = ["Allow", ["dynamodb:DescribeTable", "dynamodb:ListTagsOfResource", "dynamodb:Scan"], "arn:aws:dynamodb:*:444455556666:table/*"]
      DecryptDataStores = ["Allow", "kms:Decrypt", "*"]
      ExportAutomatedSnapshots = ["Allow", "rds:StartExportTask", [
        "arn:aws:rds:*:444455556666:snapshot:rds:*",
        "arn:aws:rds:*:444455556666:cluster-snapshot:rds:*",
      ]]
      PassExportRole    = ["Allow", "iam:PassRole", "arn:aws:iam::444455556666:role/streamsec-spoke-data-export-*"]
      ExportKeyGrant    = ["Allow", "kms:CreateGrant", "arn:aws:kms:*:444455556666:key/*"]
      ExportKeyDescribe = ["Allow", "kms:DescribeKey", "arn:aws:kms:*:444455556666:key/*"]
      SourceKeyGrant    = ["Allow", "kms:CreateGrant", "arn:aws:kms:*:444455556666:key/*"]
      SourceKeyDescribe = ["Allow", "kms:DescribeKey", "arn:aws:kms:*:444455556666:key/*"]
      ReadExports = ["Allow", ["s3:ListBucket", "s3:GetObject"], [
        "arn:aws:s3:::streamsec-spoke-data-export-444455556666-*",
        "arn:aws:s3:::streamsec-spoke-data-export-444455556666-*/*",
      ]]
      DecryptExports      = ["Allow", "kms:Decrypt", "arn:aws:kms:*:444455556666:key/*"]
      CleanUpExports      = ["Allow", "s3:DeleteObject", "arn:aws:s3:::streamsec-spoke-data-export-444455556666-*/*"]
      DenyOptedOutObjects = ["Deny", "s3:GetObject", "arn:aws:s3:::*/*"]
      DenyOptedOutStores  = ["Deny", ["s3:GetObject", "s3:ListBucket", "dynamodb:Scan", "rds:StartExportTask"], "*"]
    })
    error_message = "The spoke data policy changed."
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => statement.Condition
      if !contains(["DataStoresList", "DynamoDBRead", "ExportAutomatedSnapshots"], statement.Sid)
      }) == jsonencode({
      S3Read            = { StringEquals = { "s3:ResourceAccount" = "444455556666" } }
      ReadExports       = { StringEquals = { "s3:ResourceAccount" = "444455556666" } }
      CleanUpExports    = { StringEquals = { "s3:ResourceAccount" = "444455556666" } }
      DecryptDataStores = { StringLike = { "kms:ViaService" = ["s3.*.amazonaws.com", "dynamodb.*.amazonaws.com"] } }
      PassExportRole    = { StringEquals = { "iam:PassedToService" = "rds.amazonaws.com" } }
      ExportKeyGrant = {
        "ForAnyValue:StringEquals" = { "kms:ResourceAliases" = "alias/streamsec-spoke-data-export" }
        Bool                       = { "kms:GrantIsForAWSResource" = "true" }
      }
      ExportKeyDescribe = { "ForAnyValue:StringEquals" = { "kms:ResourceAliases" = "alias/streamsec-spoke-data-export" } }
      SourceKeyGrant = {
        StringLike = { "kms:ViaService" = "rds.*.amazonaws.com" }
        Bool       = { "kms:GrantIsForAWSResource" = "true" }
        "ForAllValues:StringEquals" = {
          "kms:GrantOperations" = [
            "Decrypt", "Encrypt", "GenerateDataKey", "GenerateDataKeyWithoutPlaintext",
            "ReEncryptFrom", "ReEncryptTo", "CreateGrant", "RetireGrant", "DescribeKey",
          ]
        }
      }
      SourceKeyDescribe = { StringLike = { "kms:ViaService" = "rds.*.amazonaws.com" } }
      DecryptExports = {
        "ForAnyValue:StringEquals" = { "kms:ResourceAliases" = "alias/streamsec-spoke-data-export" }
        StringLike                 = { "kms:ViaService" = "s3.*.amazonaws.com" }
      }
      DenyOptedOutObjects = { StringEqualsIgnoreCase = { "s3:ExistingObjectTag/stream-data-scan" = "off" } }
      DenyOptedOutStores  = { StringEqualsIgnoreCase = { "aws:ResourceTag/stream-data-scan" = "off" } }
    })
    error_message = "This account's buckets, export buckets and keys only, keys only through S3, DynamoDB and RDS, and the stream-data-scan = off opt-out."
  }
}

run "data_stores_on_export_in_each_listed_region" {
  command = plan

  variables {
    scan_data_stores    = true
    data_export_regions = ["us-east-1", "eu-central-1"]
  }

  assert {
    condition = jsonencode({ for region, set in module.data_export : region => set.bucket_name }) == jsonencode({
      "eu-central-1" = "streamsec-spoke-data-export-444455556666-eu-central-1"
      "us-east-1"    = "streamsec-spoke-data-export-444455556666-us-east-1"
    })
    error_message = "Each listed Region gets its own export set, and only those."
  }
}

run "a_bad_export_region_is_refused" {
  command = plan

  variables {
    scan_data_stores    = true
    data_export_regions = ["Europe"]
  }

  expect_failures = [var.data_export_regions]
}

# data_store_types: only the chosen types' grants, and export sets only with rds.
run "without_rds_no_export_sets_and_no_database_grants" {
  command = plan

  variables {
    scan_data_stores    = true
    data_store_types    = ["s3"]
    data_export_regions = ["us-east-1"]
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
      DecryptDataStores   = ["kms:Decrypt", ["s3.*.amazonaws.com"]]
      DenyOptedOutObjects = ["s3:GetObject", null]
      DenyOptedOutStores  = [["s3:GetObject", "s3:ListBucket"], null]
    })
    error_message = "With s3 alone, the spoke data policy may grant nothing for tables, databases or their exports."
  }

  assert {
    condition     = length(module.data_export) == 0
    error_message = "Without rds, no export set may be created in any Region."
  }

  assert {
    condition     = streamsec_aws_scanner_access_ack.this.scan_data_stores == true && streamsec_aws_scanner_access_ack.this.data_store_types == toset(["s3"])
    error_message = "The acknowledgement must report the data role with only the chosen types."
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
      keys(module.data_export) == ["eu-west-1"],
      [for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement : s.Sid] == [
        "DataStoresList", "ExportAutomatedSnapshots", "PassExportRole", "ExportKeyGrant", "ExportKeyDescribe",
        "SourceKeyGrant", "SourceKeyDescribe", "ReadExports", "DecryptExports", "CleanUpExports", "DenyOptedOutStores",
      ],
      !strcontains(aws_iam_role_policy.data_stores[0].policy, "s3:ListAllMyBuckets"),
      !strcontains(aws_iam_role_policy.data_stores[0].policy, "dynamodb:"),
    ])
    error_message = "With rds alone, the spoke keeps its export set and grants no bucket or table reads."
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

# With the hub still to be made, the export Regions must be known at plan.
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
