################################################################################
# Data stores (scan_data_stores): read only, databases through snapshot exports
################################################################################

locals {
  # One export set per resource_prefix, so two scanners in an account and Region don't share
  # one. Lowercase: bucket names take nothing else.
  data_export_name = lower("${local.name_prefix}streamsec-data-export")

  # data_store_types: each type's grants and resources only when it is chosen.
  scan_s3       = var.scan_data_stores && contains(var.data_store_types, "s3")
  scan_dynamodb = var.scan_data_stores && contains(var.data_store_types, "dynamodb")
  scan_rds      = var.scan_data_stores && contains(var.data_store_types, "rds")
  # The data policies' statements for some types only, by Sid; the rest serve every type.
  data_statement_on = {
    ListBuckets              = local.scan_s3
    BucketRegions            = local.scan_s3
    S3Read                   = local.scan_s3
    DenyOptedOutObjects      = local.scan_s3
    ListTables               = local.scan_dynamodb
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

  # Only when on, so a default install's task definitions stay as they are.
  data_stores_environment = [
    for pair in [
      { name = "COLLECTOR_SCAN_DATA_STORES", value = "true", on = var.scan_data_stores },
      # The scanner finds the export role, bucket and key alias by this name.
      { name = "COLLECTOR_DATA_EXPORT_NAME", value = local.data_export_name, on = local.scan_rds },
      # The orchestrator launches data children as this role.
      { name = "COLLECTOR_ECS_DATA_TASK_ROLE_ARN", value = one(aws_iam_role.data_task[*].arn), on = var.scan_data_stores },
      { name = "COLLECTOR_ECS_DATA_SECURITY_GROUP_ID", value = one(aws_security_group.data[*].id), on = var.scan_data_stores },
    ] : { name = pair.name, value = pair.value } if pair.on
  ]

  # Added to the orchestrator's policy.
  pass_data_task_role_statement = [
    for arn in aws_iam_role.data_task[*].arn : {
      Sid       = "PassDataTaskRole"
      Effect    = "Allow"
      Action    = "iam:PassRole"
      Resource  = arn
      Condition = { StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" } }
    }
  ]

  # The orchestrator and data roles: ECS tasks of this account only.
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

  # data_exclusions as Deny statements on the data task role, worked out per entry, so the
  # number of policies follows the list's length, known at plan even when an entry isn't.
  exclusion_entries = [
    for e in var.data_exclusions : {
      accounts   = [for v in [e] : v if can(regex("^[0-9]{12}$", v))]
      names      = [for v in [e] : v if !startswith(v, "arn:") && !can(regex("^[0-9]{12}$", v))]
      short_arns = [for v in [e] : v if startswith(v, "arn:") && length(split(":", v)) < 6]
      arns = [
        for v in [e] : {
          arn      = v
          service  = split(":", v)[2]
          resource = join(":", slice(split(":", v), 5, length(split(":", v))))
        } if startswith(v, "arn:") && length(split(":", v)) >= 6
      ]
    }
  ]
  # An automated snapshot is rds:<id>-YYYY-MM-DD-HH-MM, so a database's name can't match another's.
  rds_automated_suffix = "-????-??-??-??-??"
  exclusion_values = [
    for x in local.exclusion_entries : {
      DenyExcludedBuckets = concat(
        [for n in x.names : "arn:${local.partition}:s3:::${n}"],
        [for a in x.arns : a.arn if a.service == "s3" && length(regexall("/", a.resource)) == 0],
      )
      # A wildcard would match keys in other buckets too, so a pattern's objects are left to the bucket deny.
      DenyExcludedObjects = concat(
        [for n in x.names : "arn:${local.partition}:s3:::${n}/*" if !can(regex("[*?]", n))],
        [for a in x.arns : "${a.arn}/*" if a.service == "s3" && !can(regex("[/*?]", a.resource))],
        [for a in x.arns : a.arn if a.service == "s3" && length(regexall("/", a.resource)) > 0],
      )
      # A Scan of an index is authorized on table/<name>/index/<index>; a trailing * already covers it.
      DenyExcludedTables = flatten([
        for t in concat(
          [for n in x.names : "arn:${local.partition}:dynamodb:*:*:table/${n}"],
          [for a in x.arns : a.arn if a.service == "dynamodb"],
        ) : endswith(t, "*") ? [t] : [t, "${t}/*"]
      ])
      # RDS keeps identifiers in lower case, and IAM matches case-sensitively.
      DenyExcludedSnapshots = concat(
        [for n in x.names : "arn:${local.partition}:rds:*:*:*snapshot:rds:${lower(n)}${local.rds_automated_suffix}"],
        [
          for a in x.arns : join(":", concat(slice(split(":", a.arn), 0, 5), [
            "${startswith(a.resource, "db:") ? "snapshot" : "cluster-snapshot"}:rds:${lower(split(":", a.resource)[1])}${local.rds_automated_suffix}"
          ])) if a.service == "rds" && can(regex("^(db|cluster):.+$", a.resource))
        ],
      )
      DenyExcludedAccountBuckets = x.accounts
      DenyExcludedAccounts = flatten([
        for id in x.accounts : [
          "arn:${local.partition}:dynamodb:*:${id}:*",
          "arn:${local.partition}:rds:*:${id}:*",
          "arn:${local.partition}:iam::${id}:role/*",
        ]
      ])
      DenyExcludedArns = concat(
        x.short_arns,
        [
          for a in x.arns : a.arn
          if !contains(["s3", "dynamodb"], a.service) && !(a.service == "rds" && can(regex("^(db|cluster):.+$", a.resource)))
        ],
      )
    }
  ]
  exclusion_actions = {
    DenyExcludedBuckets        = ["s3:ListBucket", "s3:GetBucket*", "s3:GetInventoryConfiguration"]
    DenyExcludedObjects        = ["s3:GetObject"]
    DenyExcludedTables         = ["dynamodb:Scan", "dynamodb:DescribeTable", "dynamodb:ListTagsOfResource"]
    DenyExcludedSnapshots      = ["rds:StartExportTask"]
    DenyExcludedAccountBuckets = ["s3:ListBucket", "s3:GetBucket*", "s3:GetInventoryConfiguration", "s3:GetObject"]
    DenyExcludedAccounts       = ["dynamodb:Scan", "dynamodb:DescribeTable", "rds:StartExportTask", "sts:AssumeRole"]
    DenyExcludedArns           = ["s3:ListBucket", "s3:GetObject", "dynamodb:Scan", "rds:StartExportTask", "sts:AssumeRole"]
  }
  # Five entries a policy: each makes at most five values, and 25 of up to 128 characters plus
  # their ARN fit a managed policy's 6,144.
  exclusion_entries_per_policy = 5
  # A condition can't be null in IAM, so the account statement is built apart.
  exclusion_policies = [
    for chunk in [
      for i in range(ceil(length(local.exclusion_values) / local.exclusion_entries_per_policy)) :
      [for j, x in local.exclusion_values : x if floor(j / local.exclusion_entries_per_policy) == i]
      ] : concat(
      [
        for sid in keys(local.exclusion_actions) : {
          Sid      = sid
          Effect   = "Deny"
          Action   = local.exclusion_actions[sid]
          Resource = flatten([for x in chunk : x[sid]])
        } if sid != "DenyExcludedAccountBuckets" && length(flatten([for x in chunk : x[sid]])) > 0
      ],
      [
        for sid in ["DenyExcludedAccountBuckets"] : {
          Sid       = sid
          Effect    = "Deny"
          Action    = local.exclusion_actions[sid]
          Resource  = "*"
          Condition = { StringEquals = { "s3:ResourceAccount" = flatten([for x in chunk : x[sid]]) } }
        } if length(flatten([for x in chunk : x[sid]])) > 0
      ],
    )
  ]

  data_stores_network = local.scan_dynamodb && local.create_nat
  # Database exports are read from S3 too.
  check_s3_route = (local.scan_s3 || local.scan_rds) && local.byo_validate
}

module "data_export" {
  source = "../data-export"
  count  = local.scan_rds ? 1 : 0

  name             = local.data_export_name
  region           = local.region
  reader_role_arns = aws_iam_role.data_task[*].arn
  tags             = local.tags
}

# The orchestrator's own role: the task role's scan policy plus fan-out and bucket listing, so
# volume children keep the task role without them. Spoke roles trust its name, as the task role's.
resource "aws_iam_role" "orchestrator" {
  count = var.scan_data_stores ? 1 : 0

  name               = "${local.regional_name}-orch-task-role"
  assume_role_policy = local.ecs_task_trust
  tags               = local.tags
}

resource "aws_iam_role_policy" "orchestrator_scan" {
  count = var.scan_data_stores ? 1 : 0

  name   = "EBSScannerPolicy"
  role   = aws_iam_role.orchestrator[0].id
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

# The orchestrator only plans: which buckets and tables, in which Region.
resource "aws_iam_role_policy" "data_plan" {
  count = local.scan_s3 || local.scan_dynamodb ? 1 : 0

  name = "StreamScannerDataPlan"
  role = aws_iam_role.orchestrator[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [for statement in [
      {
        Sid      = "ListBuckets"
        Effect   = "Allow"
        Action   = "s3:ListAllMyBuckets"
        Resource = "*"
      },
      {
        Sid      = "ListTables"
        Effect   = "Allow"
        Action   = "dynamodb:ListTables"
        Resource = "*"
      },
      {
        Sid       = "BucketRegions"
        Effect    = "Allow"
        Action    = "s3:GetBucketLocation"
        Resource  = "arn:${local.partition}:s3:::*"
        Condition = { StringEquals = { "s3:ResourceAccount" = local.account_id } }
      },
    ] : statement if local.data_statement_on[statement.Sid]]
  })
}

# The spoke role's copy in ../volume-scanner-access must match, for every Region.
resource "aws_iam_role_policy" "data_stores" {
  count = var.scan_data_stores ? 1 : 0

  name = "StreamScannerDataStores"
  role = aws_iam_role.data_task[0].id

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
      # This account's buckets in this Region only, whatever other accounts' bucket policies allow.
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
        Condition = { StringEquals = { "s3:ResourceAccount" = local.account_id, "aws:RequestedRegion" = local.region } }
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
          StringEquals = { "kms:ViaService" = concat(
            local.scan_s3 ? ["s3.${local.region}.${local.kms_endpoint_suffix}"] : [],
            local.scan_dynamodb ? ["dynamodb.${local.region}.${local.kms_endpoint_suffix}"] : [],
          ) }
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
        Resource  = one(module.data_export[*].role_arn)
        Condition = { StringEquals = { "iam:PassedToService" = "rds.amazonaws.com" } }
      },
      # Only RDS may create the grant, never the scanner for itself.
      {
        Sid       = "ExportKeyGrant"
        Effect    = "Allow"
        Action    = "kms:CreateGrant"
        Resource  = one(module.data_export[*].key_arn)
        Condition = { Bool = { "kms:GrantIsForAWSResource" = "true" } }
      },
      {
        Sid      = "ExportKeyDescribe"
        Effect   = "Allow"
        Action   = "kms:DescribeKey"
        Resource = one(module.data_export[*].key_arn)
      },
      # A snapshot's own key: through RDS, for an AWS resource, this account's keys, the export's operations.
      {
        Sid      = "SourceKeyGrant"
        Effect   = "Allow"
        Action   = "kms:CreateGrant"
        Resource = "arn:${local.partition}:kms:${local.region}:${local.account_id}:key/*"
        Condition = {
          StringEquals = { "kms:ViaService" = "rds.${local.region}.${local.kms_endpoint_suffix}" }
          Bool         = { "kms:GrantIsForAWSResource" = "true" }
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
        Resource  = "arn:${local.partition}:kms:${local.region}:${local.account_id}:key/*"
        Condition = { StringEquals = { "kms:ViaService" = "rds.${local.region}.${local.kms_endpoint_suffix}" } }
      },
      # Exports through their own statements, so rds alone needs no S3 grant.
      {
        Sid      = "ReadExports"
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetObject"]
        Resource = concat(module.data_export[*].bucket_arn, formatlist("%s/*", module.data_export[*].bucket_arn))
      },
      {
        Sid       = "DecryptExports"
        Effect    = "Allow"
        Action    = "kms:Decrypt"
        Resource  = one(module.data_export[*].key_arn)
        Condition = { StringEquals = { "kms:ViaService" = "s3.${local.region}.${local.kms_endpoint_suffix}" } }
      },
      {
        Sid      = "CleanUpExports"
        Effect   = "Allow"
        Action   = "s3:DeleteObject"
        Resource = one(formatlist("%s/*", module.data_export[*].bucket_arn))
      },
      # The opt-out tag. A bucket's binds only with S3 ABAC on and a database's only once
      # copied to its snapshots, so the scanner also skips tagged stores itself.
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

# data_exclusions, denied in managed policies: the role's inline policies share 10,240 characters.
resource "aws_iam_policy" "data_exclusions" {
  count = var.scan_data_stores ? ceil(length(var.data_exclusions) / local.exclusion_entries_per_policy) : 0

  name   = "${local.regional_name}-data-exclusions-${count.index + 1}"
  policy = jsonencode({ Version = "2012-10-17", Statement = local.exclusion_policies[count.index] })
  tags   = local.tags
}

resource "aws_iam_role_policy_attachment" "data_exclusions" {
  count = length(aws_iam_policy.data_exclusions)

  role       = aws_iam_role.data_task[0].name
  policy_arn = aws_iam_policy.data_exclusions[count.index].arn
}

# Table scans stay off the NAT gateway. Only in the VPC this module creates, with a NAT.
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

# Data children reach S3, DynamoDB, RDS, STS, Stream, the image registry and logs over HTTPS only.
resource "aws_security_group" "data" {
  count = var.scan_data_stores ? 1 : 0

  name        = "${local.regional_name}-data-sg"
  description = "Stream Security EBS Scanner data tasks - HTTPS egress only"
  vpc_id      = local.scanner_vpc_id

  tags = merge(local.tags, { Name = "${local.regional_name}-data-sg" })
}

resource "aws_vpc_security_group_egress_rule" "data_https" {
  count = var.scan_data_stores ? 1 : 0

  security_group_id = aws_security_group.data[0].id
  description       = "HTTPS to AWS APIs, the image registry and Stream"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

# Your own VPC may use its own DNS servers.
resource "aws_vpc_security_group_egress_rule" "data_dns" {
  for_each = var.scan_data_stores && !var.create_scanner_vpc ? toset(["udp", "tcp"]) : toset([])

  security_group_id = aws_security_group.data[0].id
  description       = "DNS for VPCs with their own DNS servers"
  ip_protocol       = each.key
  from_port         = 53
  to_port           = 53
  cidr_ipv4         = "0.0.0.0/0"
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
