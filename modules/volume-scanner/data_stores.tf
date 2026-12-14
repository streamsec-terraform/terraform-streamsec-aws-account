################################################################################
# Data stores (scan_data_stores): read only, databases through snapshot exports
################################################################################

locals {
  # Only when on, so a default install's task definitions stay as they are.
  data_stores_environment = [
    for pair in [
      { name = "COLLECTOR_SCAN_DATA_STORES", value = "true" },
      # The orchestrator launches data children as this role.
      { name = "COLLECTOR_ECS_DATA_TASK_ROLE_ARN", value = one(aws_iam_role.data_task[*].arn) },
    ] : pair if var.scan_data_stores
  ]

  # Added to the orchestrator's policy: the roles its children run as.
  pass_data_task_role_statement = [
    for arns in [concat(aws_iam_role.worker[*].arn, aws_iam_role.data_task[*].arn)] : {
      Sid       = "PassChildRoles"
      Effect    = "Allow"
      Action    = "iam:PassRole"
      Resource  = arns
      Condition = { StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" } }
    } if var.scan_data_stores
  ]

  # The worker and data roles: ECS tasks of this account only.
  ecs_task_trust = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "ecs-tasks.amazonaws.com" }
        Action    = "sts:AssumeRole"
        Condition = {
          StringEquals = { "aws:SourceAccount" = local.account_id }
        }
      }
    ]
  })

  data_stores_network = var.scan_data_stores && var.create_scanner_vpc
  check_s3_route      = var.scan_data_stores && local.byo_validate
}

module "data_export" {
  source = "../data-export"
  count  = var.scan_data_stores ? 1 : 0

  name             = "streamsec-data-export"
  region           = local.region
  reader_role_arns = aws_iam_role.data_task[*].arn
  tags             = local.tags
}

# Volume children run as this role: the task role's scan policy, without the orchestrator's
# fan-out or bucket listing. Spoke roles trust its name, as the task role's.
resource "aws_iam_role" "worker" {
  count = var.scan_data_stores ? 1 : 0

  name               = "${local.regional_name}-worker-task-role"
  assume_role_policy = local.ecs_task_trust
  tags               = local.tags
}

resource "aws_iam_role_policy" "worker" {
  count = var.scan_data_stores ? 1 : 0

  name   = "EBSScannerPolicy"
  role   = aws_iam_role.worker[0].id
  policy = aws_iam_role_policy.task.policy
}

# Data children run as their own role, so the orchestrator and volume children can't read data.
resource "aws_iam_role" "data_task" {
  count = var.scan_data_stores ? 1 : 0

  name               = "${local.regional_name}-data-task-role"
  assume_role_policy = local.ecs_task_trust
  tags               = local.tags
}

# In a hub, spokes' data only through their data role, which trusts only this role's name.
resource "aws_iam_role_policy" "data_task_spokes" {
  count = var.scan_data_stores ? 1 : 0

  name = "StreamScannerSpokeData"
  role = aws_iam_role.data_task[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "AssumeSpokeDataRoles"
        Effect   = "Allow"
        Action   = "sts:AssumeRole"
        Resource = "arn:${local.partition}:iam::*:role/StreamScannerSpokeDataRole"
      },
    ]
  })
}

# The orchestrator only plans: which buckets, in which Region.
resource "aws_iam_role_policy" "data_plan" {
  count = var.scan_data_stores ? 1 : 0

  name = "StreamScannerDataPlan"
  role = aws_iam_role.task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ListBuckets"
        Effect   = "Allow"
        Action   = "s3:ListAllMyBuckets"
        Resource = "*"
      },
      {
        Sid       = "BucketRegions"
        Effect    = "Allow"
        Action    = "s3:GetBucketLocation"
        Resource  = "arn:${local.partition}:s3:::*"
        Condition = { StringEquals = { "s3:ResourceAccount" = local.account_id } }
      },
    ]
  })
}

# The spoke role's copy in ../volume-scanner-access must match, for every Region.
resource "aws_iam_role_policy" "data_stores" {
  count = var.scan_data_stores ? 1 : 0

  name = "StreamScannerDataStores"
  role = aws_iam_role.data_task[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "DataStoresList"
        Effect = "Allow"
        Action = [
          "s3:ListAllMyBuckets",
          "dynamodb:ListTables",
          "rds:DescribeDBInstances",
          "rds:DescribeDBClusters",
          "rds:DescribeDBSnapshots",
          "rds:DescribeDBClusterSnapshots",
          "rds:DescribeExportTasks",
          "rds:ListTagsForResource",
        ]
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
        Resource = "arn:${local.partition}:dynamodb:${local.region}:${local.account_id}:table/*"
      },
      # Objects and tables on customer keys, only through those two services.
      {
        Sid      = "DecryptDataStores"
        Effect   = "Allow"
        Action   = "kms:Decrypt"
        Resource = "*"
        Condition = {
          StringEquals = { "kms:ViaService" = [
            "s3.${local.region}.${local.kms_endpoint_suffix}",
            "dynamodb.${local.region}.${local.kms_endpoint_suffix}",
          ] }
        }
      },
      # Automated snapshots only: their ids start with rds:.
      {
        Sid    = "ExportAutomatedSnapshots"
        Effect = "Allow"
        Action = "rds:StartExportTask"
        Resource = [
          "arn:${local.partition}:rds:${local.region}:${local.account_id}:snapshot:rds:*",
          "arn:${local.partition}:rds:${local.region}:${local.account_id}:cluster-snapshot:rds:*",
        ]
      },
      {
        Sid       = "PassExportRole"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = module.data_export[0].role_arn
        Condition = { StringEquals = { "iam:PassedToService" = ["rds.amazonaws.com", "export.rds.amazonaws.com"] } }
      },
      # Only RDS may create the grant, never the scanner for itself.
      {
        Sid       = "ExportKeyGrant"
        Effect    = "Allow"
        Action    = "kms:CreateGrant"
        Resource  = module.data_export[0].key_arn
        Condition = { Bool = { "kms:GrantIsForAWSResource" = "true" } }
      },
      {
        Sid      = "ExportKeyDescribe"
        Effect   = "Allow"
        Action   = "kms:DescribeKey"
        Resource = module.data_export[0].key_arn
      },
      {
        Sid      = "SourceKeyGrant"
        Effect   = "Allow"
        Action   = ["kms:CreateGrant", "kms:DescribeKey"]
        Resource = "*"
        Condition = {
          StringEquals = { "kms:ViaService" = "rds.${local.region}.${local.kms_endpoint_suffix}" }
          BoolIfExists = { "kms:GrantIsForAWSResource" = "true" }
        }
      },
      {
        Sid      = "CleanUpExports"
        Effect   = "Allow"
        Action   = "s3:DeleteObject"
        Resource = "${module.data_export[0].bucket_arn}/*"
      },
      # The opt-out tag. A bucket's binds only with S3 ABAC on and a database's only once
      # copied to its snapshots, so the scanner also skips tagged stores itself.
      {
        Sid       = "DenyOptedOutObjects"
        Effect    = "Deny"
        Action    = "s3:GetObject"
        Resource  = "arn:${local.partition}:s3:::*/*"
        Condition = { StringEqualsIgnoreCase = { "s3:ExistingObjectTag/streamsec:data-scan" = "off" } }
      },
      {
        Sid       = "DenyOptedOutStores"
        Effect    = "Deny"
        Action    = ["s3:GetObject", "s3:ListBucket", "dynamodb:Scan", "rds:StartExportTask"]
        Resource  = "*"
        Condition = { StringEqualsIgnoreCase = { "aws:ResourceTag/streamsec:data-scan" = "off" } }
      },
    ]
  })
}

# Table scans stay off the NAT gateway. Only in the VPC this module creates.
data "aws_vpc_endpoint_service" "dynamodb" {
  count = local.data_stores_network ? 1 : 0

  service_name = "${local.vpc_endpoint_service_prefix}com.amazonaws.${local.region}.dynamodb"
  service_type = "Gateway"
}

resource "aws_vpc_endpoint" "dynamodb" {
  count = local.data_stores_network ? 1 : 0

  vpc_id            = aws_vpc.this[0].id
  service_name      = data.aws_vpc_endpoint_service.dynamodb[0].service_name
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private[0].id]

  tags = merge(local.tags, { Name = "${local.regional_name}-dynamodb-endpoint" })
}

# In your own subnets, sampled S3 data without an S3 gateway route may be billed per GB
# (through a NAT): reported in an output, never a failure.
data "aws_prefix_list" "s3" {
  count = local.check_s3_route ? 1 : 0

  filter {
    name   = "prefix-list-name"
    values = ["*com.amazonaws.${local.region}.s3"]
  }
}

data "aws_route_tables" "byo_s3_route" {
  for_each = local.check_s3_route ? local.byo_subnets : {}

  filter {
    name   = "route-table-id"
    values = [data.aws_route_table.byo_explicit[each.key].id]
  }

  filter {
    name   = "route.destination-prefix-list-id"
    values = [data.aws_prefix_list.s3[0].id]
  }
}

locals {
  byo_subnets_without_s3_route = [
    for key, tables in data.aws_route_tables.byo_s3_route : local.byo_subnets[key] if length(tables.ids) == 0
  ]
}
