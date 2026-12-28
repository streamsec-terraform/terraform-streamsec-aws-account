################################################################################
# Data stores (scan_data_stores): read only; databases through snapshot copies shared with the hub
################################################################################

locals {
  account_id = data.aws_caller_identity.current.account_id

  # data_store_types: each type's grants only when it is chosen.
  scan_s3       = var.scan_data_stores && contains(var.data_store_types, "s3")
  scan_dynamodb = var.scan_data_stores && contains(var.data_store_types, "dynamodb")
  scan_rds      = var.scan_data_stores && contains(var.data_store_types, "rds")
  # The data policy's statements for some types only, by Sid; the rest serve every type.
  data_statement_on = {
    S3Read               = local.scan_s3
    DenyOptedOutObjects  = local.scan_s3
    DynamoDBRead         = local.scan_dynamodb
    DecryptDataStores    = local.scan_s3 || local.scan_dynamodb
    CopyFromSources      = local.scan_rds
    CopyToOwnCopies      = local.scan_rds
    ShareAndDeleteCopies = local.scan_rds
    CheckCopiesSharing   = local.scan_rds
    CopyKeyUse           = local.scan_rds
    CopyKeyGrant         = local.scan_rds
  }

  # This account's snapshot copies, in the scanner's id form, so no snapshot of yours can match by chance.
  snapshot_copy_arns = [
    for type in ["snapshot", "cluster-snapshot"] : "arn:${local.partition}:rds:*:${local.account_id}:${type}:stream-scan-?????????-??????????"
  ]
  # This account's keys, for the source snapshots, and the hub account's, for its copy key.
  copy_key_arns = [for account in [local.account_id, local.hub.hub_cloud_account_id] : "arn:${local.partition}:kms:*:${account}:key/*"]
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

# The hub's own data reads in ../volume-scanner, for every Region; databases are copied for the hub to restore.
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
      # A database's latest automated snapshot, copied under the hub's key to a copy tagged as the scanner's.
      {
        Sid    = "CopyFromSources"
        Effect = "Allow"
        Action = ["rds:CopyDBSnapshot", "rds:CopyDBClusterSnapshot"]
        Resource = [
          "arn:${local.partition}:rds:*:${local.account_id}:snapshot:rds:*",
          "arn:${local.partition}:rds:*:${local.account_id}:cluster-snapshot:rds:*",
        ]
      },
      {
        Sid      = "CopyToOwnCopies"
        Effect   = "Allow"
        Action   = ["rds:CopyDBSnapshot", "rds:CopyDBClusterSnapshot", "rds:AddTagsToResource"]
        Resource = local.snapshot_copy_arns
        Condition = {
          StringEquals                = { "aws:RequestTag/streamsec:scanner-copy" = "true" }
          "ForAllValues:StringEquals" = { "aws:TagKeys" = ["streamsec:scanner-copy", "streamsec:scanner-source"] }
        }
      },
      # A copy is shared with the hub, checked to be shared with it alone, and deleted after the hub's read; nothing
      # else is changed or deleted.
      {
        Sid    = "ShareAndDeleteCopies"
        Effect = "Allow"
        Action = ["rds:ModifyDBSnapshotAttribute", "rds:ModifyDBClusterSnapshotAttribute", "rds:DeleteDBSnapshot",
        "rds:DeleteDBClusterSnapshot"]
        Resource  = local.snapshot_copy_arns
        Condition = { StringEquals = { "aws:ResourceTag/streamsec:scanner-copy" = "true" } }
      },
      # Read only, by name alone, as the console's stack does: who a copy is shared with.
      {
        Sid      = "CheckCopiesSharing"
        Effect   = "Allow"
        Action   = ["rds:DescribeDBSnapshotAttributes", "rds:DescribeDBClusterSnapshotAttributes"]
        Resource = local.snapshot_copy_arns
      },
      # The source snapshot's key and the hub's copy key, only through RDS.
      {
        Sid       = "CopyKeyUse"
        Effect    = "Allow"
        Action    = ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"]
        Resource  = local.copy_key_arns
        Condition = { StringLike = { "kms:ViaService" = "rds.*.${local.endpoint_suffix}" } }
      },
      {
        Sid      = "CopyKeyGrant"
        Effect   = "Allow"
        Action   = "kms:CreateGrant"
        Resource = local.copy_key_arns
        Condition = {
          StringLike = { "kms:ViaService" = "rds.*.${local.endpoint_suffix}" }
          Bool       = { "kms:GrantIsForAWSResource" = "true" }
        }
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
          local.scan_rds ? ["rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot", "rds:CopyDBSnapshot", "rds:CopyDBClusterSnapshot"] : [],
        )
        Resource  = "*"
        Condition = { StringEqualsIgnoreCase = { "aws:ResourceTag/stream-data-scan" = "off" } }
      },
    ] : statement if lookup(local.data_statement_on, statement.Sid, true)]
  })
}
