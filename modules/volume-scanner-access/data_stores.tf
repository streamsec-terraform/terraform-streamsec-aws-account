################################################################################
# Data stores (scan_data_stores): read only, databases through snapshot exports
################################################################################

data "aws_region" "current" {
  count = var.scan_data_stores ? 1 : 0
}

locals {
  account_id = data.aws_caller_identity.current.account_id

  # data_store_types: each type's grants and export sets only when it is chosen.
  scan_s3       = var.scan_data_stores && contains(var.data_store_types, "s3")
  scan_dynamodb = var.scan_data_stores && contains(var.data_store_types, "dynamodb")
  scan_rds      = var.scan_data_stores && contains(var.data_store_types, "rds")
  # The data policy's statements for some types only, by Sid; the rest serve every type.
  data_statement_on = {
    S3Read                   = local.scan_s3
    DenyOptedOutObjects      = local.scan_s3
    DynamoDBRead             = local.scan_dynamodb
    DecryptDataStores        = local.scan_s3 || local.scan_dynamodb
    ExportAutomatedSnapshots = local.scan_rds
    PassExportRole           = local.scan_rds
    ExportKeyGrant           = local.scan_rds
    ExportKeyDescribe        = local.scan_rds
    SourceKeyGrant           = local.scan_rds
    SourceKeyDescribe        = local.scan_rds
    ReadExports              = local.scan_rds
    DecryptExports           = local.scan_rds
    CleanUpExports           = local.scan_rds
  }

  data_export_regions = local.scan_rds ? toset(
    length(var.data_export_regions) > 0 ? var.data_export_regions : [one(data.aws_region.current[*].region)]
  ) : toset([])
}

# One per Region, each with its own bucket and key; IAM names carry the Region.
module "data_export" {
  source   = "../data-export"
  for_each = local.data_export_regions

  name             = "streamsec-spoke-data-export"
  region           = each.key
  reader_role_arns = aws_iam_role.data[*].arn
  tags             = var.tags
}

# Data reads on their own role, which only the hub's data task role may assume, so the hub's
# orchestrator and volume children, which assume StreamScannerSpokeRole, can't read data.
resource "aws_iam_role" "data" {
  count = var.scan_data_stores ? 1 : 0

  name                 = "StreamScannerSpokeDataRole"
  description          = "Lets the Stream Security data scanner in the hub account read samples in this account."
  max_session_duration = 3600

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { AWS = "arn:${local.partition}:iam::${local.hub.hub_cloud_account_id}:root" }
        Action    = "sts:AssumeRole"
        Condition = {
          StringEquals = { "sts:ExternalId" = local.hub.external_id }
          # The hub's data task role, as the console's stack and ../volume-scanner name it.
          StringLike = {
            "aws:PrincipalArn" = [
              for pattern in ["streamsec-scanner-data-*", "*streamsec-ebs-scanner-tf-*-data-task-role"] :
              "arn:${local.partition}:iam::${local.hub.hub_cloud_account_id}:role/${pattern}"
            ]
          }
        }
      },
    ]
  })

  tags = merge(var.tags, { "streamsec:component" = "scanner-access" })
}

# The hub's own data policy in ../volume-scanner, for every Region: the export sets
# are found by name and alias.
resource "aws_iam_role_policy" "data_stores" {
  count = var.scan_data_stores ? 1 : 0

  name = "StreamScannerDataStores"
  role = aws_iam_role.data[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [for statement in [
      {
        Sid    = "DataStoresList"
        Effect = "Allow"
        Action = concat(
          local.scan_s3 ? ["s3:ListAllMyBuckets"] : [],
          local.scan_dynamodb ? ["dynamodb:ListTables"] : [],
          local.scan_rds ? [
            "rds:DescribeDBInstances",
            "rds:DescribeDBClusters",
            "rds:DescribeDBSnapshots",
            "rds:DescribeDBClusterSnapshots",
            "rds:DescribeExportTasks",
            "rds:ListTagsForResource",
          ] : [],
        )
        Resource = "*"
      },
      # This account's buckets only, whatever other accounts' bucket policies allow.
      {
        Sid    = "S3Read"
        Effect = "Allow"
        Action = [
          "s3:GetBucketLocation",
          "s3:GetBucketRequestPayment",
          "s3:GetBucketTagging",
          "s3:GetInventoryConfiguration",
          "s3:ListBucket",
          "s3:GetObject",
        ]
        Resource = [
          "arn:${local.partition}:s3:::*",
          "arn:${local.partition}:s3:::*/*",
        ]
        Condition = { StringEquals = { "s3:ResourceAccount" = local.account_id } }
      },
      {
        Sid      = "DynamoDBRead"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable", "dynamodb:ListTagsOfResource", "dynamodb:Scan"]
        Resource = "arn:${local.partition}:dynamodb:*:${local.account_id}:table/*"
      },
      {
        Sid      = "DecryptDataStores"
        Effect   = "Allow"
        Action   = "kms:Decrypt"
        Resource = "*"
        Condition = {
          StringLike = { "kms:ViaService" = concat(
            local.scan_s3 ? ["s3.*.${local.endpoint_suffix}"] : [],
            local.scan_dynamodb ? ["dynamodb.*.${local.endpoint_suffix}"] : [],
          ) }
        }
      },
      {
        Sid    = "ExportAutomatedSnapshots"
        Effect = "Allow"
        Action = "rds:StartExportTask"
        Resource = [
          "arn:${local.partition}:rds:*:${local.account_id}:snapshot:rds:*",
          "arn:${local.partition}:rds:*:${local.account_id}:cluster-snapshot:rds:*",
        ]
      },
      {
        Sid       = "PassExportRole"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = "arn:${local.partition}:iam::${local.account_id}:role/streamsec-spoke-data-export-*"
        Condition = { StringEquals = { "iam:PassedToService" = "rds.amazonaws.com" } }
      },
      {
        Sid      = "ExportKeyGrant"
        Effect   = "Allow"
        Action   = "kms:CreateGrant"
        Resource = "arn:${local.partition}:kms:*:${local.account_id}:key/*"
        Condition = {
          "ForAnyValue:StringEquals" = { "kms:ResourceAliases" = "alias/streamsec-spoke-data-export" }
          Bool                       = { "kms:GrantIsForAWSResource" = "true" }
        }
      },
      {
        Sid       = "ExportKeyDescribe"
        Effect    = "Allow"
        Action    = "kms:DescribeKey"
        Resource  = "arn:${local.partition}:kms:*:${local.account_id}:key/*"
        Condition = { "ForAnyValue:StringEquals" = { "kms:ResourceAliases" = "alias/streamsec-spoke-data-export" } }
      },
      # A snapshot's own key: through RDS, for an AWS resource, this account's keys, the export's operations.
      {
        Sid      = "SourceKeyGrant"
        Effect   = "Allow"
        Action   = "kms:CreateGrant"
        Resource = "arn:${local.partition}:kms:*:${local.account_id}:key/*"
        Condition = {
          StringLike = { "kms:ViaService" = "rds.*.${local.endpoint_suffix}" }
          Bool       = { "kms:GrantIsForAWSResource" = "true" }
          "ForAllValues:StringEquals" = {
            "kms:GrantOperations" = [
              "Decrypt", "Encrypt", "GenerateDataKey", "GenerateDataKeyWithoutPlaintext",
              "ReEncryptFrom", "ReEncryptTo", "CreateGrant", "RetireGrant", "DescribeKey",
            ]
          }
        }
      },
      {
        Sid       = "SourceKeyDescribe"
        Effect    = "Allow"
        Action    = "kms:DescribeKey"
        Resource  = "arn:${local.partition}:kms:*:${local.account_id}:key/*"
        Condition = { StringLike = { "kms:ViaService" = "rds.*.${local.endpoint_suffix}" } }
      },
      # Exports through their own statements, so rds alone needs no S3 grant.
      {
        Sid    = "ReadExports"
        Effect = "Allow"
        Action = ["s3:ListBucket", "s3:GetObject"]
        Resource = [
          "arn:${local.partition}:s3:::streamsec-spoke-data-export-${local.account_id}-*",
          "arn:${local.partition}:s3:::streamsec-spoke-data-export-${local.account_id}-*/*",
        ]
        # Bucket names are global: only this account's.
        Condition = { StringEquals = { "s3:ResourceAccount" = local.account_id } }
      },
      {
        Sid      = "DecryptExports"
        Effect   = "Allow"
        Action   = "kms:Decrypt"
        Resource = "arn:${local.partition}:kms:*:${local.account_id}:key/*"
        Condition = {
          "ForAnyValue:StringEquals" = { "kms:ResourceAliases" = "alias/streamsec-spoke-data-export" }
          StringLike                 = { "kms:ViaService" = "s3.*.${local.endpoint_suffix}" }
        }
      },
      {
        Sid       = "CleanUpExports"
        Effect    = "Allow"
        Action    = "s3:DeleteObject"
        Resource  = "arn:${local.partition}:s3:::streamsec-spoke-data-export-${local.account_id}-*/*"
        Condition = { StringEquals = { "s3:ResourceAccount" = local.account_id } }
      },
      {
        Sid       = "DenyOptedOutObjects"
        Effect    = "Deny"
        Action    = "s3:GetObject"
        Resource  = "arn:${local.partition}:s3:::*/*"
        Condition = { StringEqualsIgnoreCase = { "s3:ExistingObjectTag/stream-data-scan" = "off" } }
      },
      {
        Sid    = "DenyOptedOutStores"
        Effect = "Deny"
        Action = concat(
          local.scan_s3 ? ["s3:GetObject", "s3:ListBucket"] : [],
          local.scan_dynamodb ? ["dynamodb:Scan"] : [],
          local.scan_rds ? ["rds:StartExportTask"] : [],
        )
        Resource  = "*"
        Condition = { StringEqualsIgnoreCase = { "aws:ResourceTag/stream-data-scan" = "off" } }
      },
    ] : statement if lookup(local.data_statement_on, statement.Sid, true)]
  })
}
