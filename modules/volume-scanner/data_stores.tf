################################################################################
# Data stores (scan_data_stores): read only, databases through temporary copies
################################################################################

locals {
  # data_store_types: each type's grants and resources only when it is chosen.
  scan_s3       = var.scan_data_stores && contains(var.data_store_types, "s3")
  scan_dynamodb = var.scan_data_stores && contains(var.data_store_types, "dynamodb")
  scan_rds      = var.scan_data_stores && contains(var.data_store_types, "rds")
  scan_kinesis  = var.scan_data_stores && contains(var.data_store_types, "kinesis")
  # Copies need a DB subnet group: the module's VPC makes one, your own VPC needs db_subnet_ids.
  db_network = local.scan_rds && (var.create_scanner_vpc || length(var.db_subnet_ids) > 0)
  # The data policies' statements for some types only, by Sid; the rest serve every type.
  data_statement_on = {
    ListBuckets        = local.scan_s3
    BucketRegions      = local.scan_s3
    S3Read             = local.scan_s3
    ListTables         = local.scan_dynamodb
    DynamoDBRead       = local.scan_dynamodb
    ListStreams        = local.scan_kinesis
    KinesisRead        = local.scan_kinesis
    DecryptDataStores  = local.scan_s3 || local.scan_dynamodb || local.scan_kinesis
    RestoreCopies      = local.db_network
    RestoreFromSources = local.db_network
    RestoreFromCovered = local.db_network
    ChangeOwnCopies    = local.db_network
    CopyKeyUse         = local.db_network
    CopyKeyGrant       = local.db_network
    SourceKeyGrant     = local.scan_rds
    SourceKeyDescribe  = local.scan_rds
    RdsServiceRole     = local.db_network
  }

  # Lower case: RDS stores subnet group names so, and IAM matches ARNs case-sensitively.
  db_subnet_group_name = lower("${local.name_prefix}streamsec-scanner-db-tf-${local.region}")
  rds_arn_prefix       = "arn:${local.partition}:rds:${local.region}:${local.account_id}"
  # The scanner's copies: named stream-scan-<id> and tagged streamsec:scanner-copy = true.
  # The scanner's copy ids have this form, so no customer database can match by chance.
  db_copy_arns = ["${local.rds_arn_prefix}:db:stream-scan-?????????-??????????*", "${local.rds_arn_prefix}:cluster:stream-scan-?????????-??????????*"]
  # With covered_accounts_org_id, the copy key's covered accounts must be in that organization.
  covered_org_only = { for k, v in { "aws:PrincipalOrgID" = var.covered_accounts_org_id } : k => v if v != null }
  # Covered accounts' snapshot copies, shared with this account under the copy key.
  spoke_copy_snapshot_arns = [
    for type in ["snapshot", "cluster-snapshot"] : "arn:${local.partition}:rds:${local.region}:*:${type}:stream-scan-?????????-??????????"
  ]

  # Only when on, so a default install's task definitions stay as they are.
  data_stores_environment = [
    for pair in [
      { name = "COLLECTOR_SCAN_DATA_STORES", value = "true", on = var.scan_data_stores },
      # The orchestrator launches data children as this role.
      { name = "COLLECTOR_ECS_DATA_TASK_ROLE_ARN", value = one(aws_iam_role.data_task[*].arn), on = var.scan_data_stores },
      { name = "COLLECTOR_ECS_DATA_SECURITY_GROUP_ID", value = one(aws_security_group.data[*].id), on = var.scan_data_stores },
      # Where database copies go. Unset without db_subnet_ids in your own VPC: the scanner reports it.
      { name = "COLLECTOR_DB_SUBNET_GROUP", value = one(aws_db_subnet_group.copies[*].name), on = local.db_network },
      { name = "COLLECTOR_DB_SECURITY_GROUP_ID", value = one(aws_security_group.copies[*].id), on = local.db_network },
      { name = "COLLECTOR_DB_COPY_KEY", value = one(aws_kms_key.copies[*].arn), on = local.db_network },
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
          if !contains(["s3", "dynamodb"], a.service) && !(a.service == "kinesis" && local.scan_kinesis) && !(a.service == "rds" && can(regex("^(db|cluster):.+$", a.resource)))
        ],
      )
      # With kinesis chosen, a name, an account or a stream ARN also denies streams; without it, nothing changes.
      DenyExcludedStreams = concat(
        [for n in x.names : "arn:${local.partition}:kinesis:*:*:stream/${n}" if local.scan_kinesis],
        [for id in x.accounts : "arn:${local.partition}:kinesis:*:${id}:*" if local.scan_kinesis],
        [for a in x.arns : a.arn if a.service == "kinesis" && local.scan_kinesis],
      )
    }
  ]
  exclusion_actions = {
    DenyExcludedBuckets        = ["s3:ListBucket", "s3:GetBucket*", "s3:GetInventoryConfiguration"]
    DenyExcludedObjects        = ["s3:GetObject"]
    DenyExcludedTables         = ["dynamodb:Scan", "dynamodb:DescribeTable", "dynamodb:ListTagsOfResource"]
    DenyExcludedSnapshots      = ["rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot"]
    DenyExcludedAccountBuckets = ["s3:ListBucket", "s3:GetBucket*", "s3:GetInventoryConfiguration", "s3:GetObject"]
    DenyExcludedAccounts       = ["dynamodb:Scan", "dynamodb:DescribeTable", "rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot", "sts:AssumeRole"]
    DenyExcludedArns           = ["s3:ListBucket", "s3:GetObject", "dynamodb:Scan", "rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot", "sts:AssumeRole"]
    DenyExcludedStreams        = ["kinesis:GetRecords", "kinesis:GetShardIterator", "kinesis:DescribeStreamSummary"]
  }
  # Five entries a policy: each makes at most six values (five without kinesis), and 30 of up to
  # 128 characters plus their ARN fit a managed policy's 6,144.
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
  check_s3_route      = local.scan_s3 && local.byo_validate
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

# The orchestrator only plans: which buckets, tables and streams, in which Region.
resource "aws_iam_role_policy" "data_plan" {
  count = local.scan_s3 || local.scan_dynamodb || local.scan_kinesis ? 1 : 0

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
        Sid      = "ListStreams"
        Effect   = "Allow"
        Action   = "kinesis:ListStreams"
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

# ../volume-scanner-access grants spokes the same reads, for every Region; their database copies are restored here.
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
          local.scan_kinesis ? ["kinesis:ListStreams"] : [],
          local.scan_rds ? [
            "rds:DescribeDBInstances",
            "rds:DescribeDBClusters",
            "rds:DescribeDBSnapshots",
            "rds:DescribeDBClusterSnapshots",
            "rds:DescribeOrderableDBInstanceOptions",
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
      # Records from a recent window; no consumer's position moves.
      {
        Sid      = "KinesisRead"
        Effect   = "Allow"
        Action   = ["kinesis:DescribeStreamSummary", "kinesis:ListTagsForStream", "kinesis:ListShards", "kinesis:GetShardIterator", "kinesis:GetRecords"]
        Resource = "arn:${local.partition}:kinesis:${local.region}:${local.account_id}:stream/*"
      },
      # Objects, tables and records on customer keys, only through those services.
      {
        Sid      = "DecryptDataStores"
        Effect   = "Allow"
        Action   = "kms:Decrypt"
        Resource = "*"
        Condition = {
          StringEquals = { "kms:ViaService" = concat(
            local.scan_s3 ? ["s3.${local.region}.${local.kms_endpoint_suffix}"] : [],
            local.scan_dynamodb ? ["dynamodb.${local.region}.${local.kms_endpoint_suffix}"] : [],
            local.scan_kinesis ? ["kinesis.${local.region}.${local.kms_endpoint_suffix}"] : [],
          ) }
        }
      },
      # A copy from this account's automated snapshots or a covered account's shared copy, named and tagged as the scanner's at create, with no other tag.
      {
        Sid      = "RestoreCopies"
        Effect   = "Allow"
        Action   = ["rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot", "rds:CreateDBInstance", "rds:AddTagsToResource"]
        Resource = local.db_copy_arns
        Condition = {
          StringEquals                = { "aws:RequestTag/streamsec:scanner-copy" = "true" }
          "ForAllValues:StringEquals" = { "aws:TagKeys" = ["streamsec:scanner-copy", "streamsec:scanner-source"] }
        }
      },
      {
        Sid    = "RestoreFromSources"
        Effect = "Allow"
        Action = ["rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot", "rds:CreateDBInstance"]
        Resource = [
          "${local.rds_arn_prefix}:snapshot:rds:*",
          "${local.rds_arn_prefix}:cluster-snapshot:rds:*",
          "${local.rds_arn_prefix}:subgrp:${local.db_subnet_group_name}",
          "${local.rds_arn_prefix}:og:*",
          "${local.rds_arn_prefix}:pg:*",
          "${local.rds_arn_prefix}:cluster-pg:*",
        ]
      },
      # Covered accounts' shared copies, and an instance copy's option group, which RDS checks in the covered account;
      # with covered_accounts_org_id, only from accounts in that organization.
      merge({
        Sid      = "RestoreFromCovered"
        Effect   = "Allow"
        Action   = ["rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot"]
        Resource = concat(local.spoke_copy_snapshot_arns, ["arn:${local.partition}:rds:${local.region}:*:og:*"])
      }, var.covered_accounts_org_id == null ? {} : { Condition = { StringEquals = { "aws:ResourceOrgID" = var.covered_accounts_org_id } } }),
      # A copy's master password, and its deletion after the read.
      {
        Sid       = "ChangeOwnCopies"
        Effect    = "Allow"
        Action    = ["rds:ModifyDBInstance", "rds:ModifyDBCluster", "rds:DeleteDBInstance", "rds:DeleteDBCluster"]
        Resource  = local.db_copy_arns
        Condition = { StringEquals = { "aws:ResourceTag/streamsec:scanner-copy" = "true" } }
      },
      # The copy key, which encrypts covered accounts' shared snapshots, only through RDS.
      {
        Sid       = "CopyKeyUse"
        Effect    = "Allow"
        Action    = ["kms:Decrypt", "kms:DescribeKey", "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*"]
        Resource  = one(aws_kms_key.copies[*].arn)
        Condition = { StringEquals = { "kms:ViaService" = "rds.${local.region}.${local.kms_endpoint_suffix}" } }
      },
      {
        Sid      = "CopyKeyGrant"
        Effect   = "Allow"
        Action   = "kms:CreateGrant"
        Resource = one(aws_kms_key.copies[*].arn)
        Condition = {
          StringEquals = { "kms:ViaService" = "rds.${local.region}.${local.kms_endpoint_suffix}" }
          Bool         = { "kms:GrantIsForAWSResource" = "true" }
        }
      },
      # A snapshot's own key: through RDS, for an AWS resource, this account's keys, RDS's operations.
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
      # The first restore in an account that never used RDS creates RDS's service-linked role.
      {
        Sid       = "RdsServiceRole"
        Effect    = "Allow"
        Action    = "iam:CreateServiceLinkedRole"
        Resource  = "arn:${local.partition}:iam::${local.account_id}:role/aws-service-role/rds.amazonaws.com/AWSServiceRoleForRDS"
        Condition = { StringEquals = { "iam:AWSServiceName" = "rds.amazonaws.com" } }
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

# Data children reach S3, DynamoDB, RDS, STS, Stream, the image registry and logs over HTTPS,
# and with rds their database copies.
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

################################################################################
# Database copies (rds): a DB subnet group in two zones, a security group
# that admits only data tasks, and the key for covered accounts' copies
################################################################################

locals {
  db_ports = { mysql = 3306, postgres = 5432 }

  # Two blocks overlap when they share a network at the shorter prefix.
  db_cidr_prefix   = min(tonumber(split("/", var.scanner_vpc_cidr)[1]), tonumber(split("/", var.scanner_db_cidr)[1]))
  db_cidr_overlaps = cidrhost("${split("/", var.scanner_vpc_cidr)[0]}/${local.db_cidr_prefix}", 0) == cidrhost("${split("/", var.scanner_db_cidr)[0]}/${local.db_cidr_prefix}", 0)
  db_azs           = slice(local.available_azs, 0, min(2, length(local.available_azs)))

  # Keyed by index, as byo_subnets, so the keys are known at plan.
  db_subnet_ids     = [for id in var.db_subnet_ids : trimspace(id)]
  db_subnet_lookups = local.db_network && local.byo_validate ? { for index, id in local.db_subnet_ids : tostring(index) => id } : {}
  db_subnet_azs     = distinct([for subnet in data.aws_subnet.db : subnet.availability_zone])
  db_wrong_vpc_subnets = [
    for subnet in data.aws_subnet.db : subnet.id if local.byo_vpc_id != "" && subnet.vpc_id != local.byo_vpc_id
  ]
}

# The module's VPC is single-zone and its CIDR fully used, so the copies' subnets get a block of their own.
resource "aws_vpc_ipv4_cidr_block_association" "db" {
  count = local.db_network && var.create_scanner_vpc ? 1 : 0

  vpc_id     = aws_vpc.this[0].id
  cidr_block = var.scanner_db_cidr

  lifecycle {
    # A precondition, not a validation: cross-variable validation needs Terraform 1.9.
    precondition {
      condition     = !local.db_cidr_overlaps
      error_message = "scanner_db_cidr ${var.scanner_db_cidr} overlaps scanner_vpc_cidr ${var.scanner_vpc_cidr}. Pick a block outside it."
    }
  }
}

# No route table association: the VPC's main table has only local routes, all a copy needs.
resource "aws_subnet" "db" {
  count = length(aws_vpc_ipv4_cidr_block_association.db) * 2

  vpc_id                  = aws_vpc_ipv4_cidr_block_association.db[0].vpc_id
  cidr_block              = cidrsubnet(var.scanner_db_cidr, 1, count.index)
  availability_zone       = element(local.db_azs, count.index)
  map_public_ip_on_launch = false

  tags = merge(local.tags, { Name = "${local.name}-db-subnet-${count.index + 1}" })

  lifecycle {
    precondition {
      condition     = length(local.db_azs) == 2
      error_message = "Database copies need subnets in two availability zones, and ${local.region} offers ${length(local.db_azs)}. Leave rds out of data_store_types in this region."
    }
  }
}

data "aws_subnet" "db" {
  for_each = local.db_subnet_lookups

  id = each.value
}

resource "aws_db_subnet_group" "copies" {
  count = local.db_network ? 1 : 0

  name        = local.db_subnet_group_name
  description = "Stream Security scanner database copies"
  subnet_ids  = var.create_scanner_vpc ? aws_subnet.db[*].id : local.db_subnet_ids

  tags = merge(local.tags, { Name = local.db_subnet_group_name })

  lifecycle {
    precondition {
      condition     = !var.create_scanner_vpc || length(var.db_subnet_ids) == 0
      error_message = "db_subnet_ids were supplied while create_scanner_vpc is true, so they would be ignored: the module makes the copies' subnets in its own VPC. Drop db_subnet_ids, or set create_scanner_vpc = false."
    }

    precondition {
      condition     = !local.byo_validate || length(local.db_subnet_azs) >= 2
      error_message = "db_subnet_ids are all in ${join(", ", local.db_subnet_azs)}. RDS needs a DB subnet group in at least two availability zones."
    }

    precondition {
      condition     = length(local.db_wrong_vpc_subnets) == 0
      error_message = "db_subnet_ids ${join(", ", local.db_wrong_vpc_subnets)} are not in VPC ${local.byo_vpc_id}. Pick subnets from vpc_id: the copies must be reachable from the data tasks."
    }
  }
}

# Egress none: Terraform removes the default rule, and a copy needs no outbound traffic.
resource "aws_security_group" "copies" {
  count = local.db_network ? 1 : 0

  name        = "${local.name_prefix}streamsec-scanner-db-copy-tf-${local.region}"
  description = "Stream Security scanner database copies - from data tasks only"
  vpc_id      = local.scanner_vpc_id

  tags = merge(local.tags, { Name = "${local.name_prefix}streamsec-scanner-db-copy-tf-${local.region}" })
}

resource "aws_vpc_security_group_ingress_rule" "copies" {
  for_each = local.db_network ? local.db_ports : {}

  security_group_id            = aws_security_group.copies[0].id
  description                  = "${each.key} from the scanner data tasks"
  ip_protocol                  = "tcp"
  from_port                    = each.value
  to_port                      = each.value
  referenced_security_group_id = aws_security_group.data[0].id
}

resource "aws_vpc_security_group_egress_rule" "data_copies" {
  for_each = local.db_network ? local.db_ports : {}

  security_group_id            = aws_security_group.data[0].id
  description                  = "${each.key} to the scanner database copies"
  ip_protocol                  = "tcp"
  from_port                    = each.value
  to_port                      = each.value
  referenced_security_group_id = aws_security_group.copies[0].id
}

# Covered accounts copy their snapshots under this key and share them with this account only.
resource "aws_kms_key" "copies" {
  count = local.db_network ? 1 : 0

  description         = "Stream Security scanner database copies"
  enable_key_rotation = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "ThisAccount"
        Effect    = "Allow"
        Principal = { AWS = "arn:${local.partition}:iam::${local.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      # Covered accounts' data roles, only through RDS in this Region.
      {
        Sid       = "SpokeDataRoles"
        Effect    = "Allow"
        Principal = { AWS = "*" }
        Action    = ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"]
        Resource  = "*"
        Condition = {
          ArnLike      = { "aws:PrincipalArn" = "arn:${local.partition}:iam::*:role/StreamScannerSpokeDataRole" }
          StringEquals = merge({ "kms:ViaService" = "rds.${local.region}.${local.kms_endpoint_suffix}" }, local.covered_org_only)
        }
      },
      {
        Sid       = "SpokeDataRoleGrants"
        Effect    = "Allow"
        Principal = { AWS = "*" }
        Action    = "kms:CreateGrant"
        Resource  = "*"
        Condition = {
          ArnLike      = { "aws:PrincipalArn" = "arn:${local.partition}:iam::*:role/StreamScannerSpokeDataRole" }
          StringEquals = merge({ "kms:ViaService" = "rds.${local.region}.${local.kms_endpoint_suffix}" }, local.covered_org_only)
          Bool         = { "kms:GrantIsForAWSResource" = "true" }
        }
      },
    ]
  })

  tags = merge(local.tags, { Name = "${local.name_prefix}streamsec-scanner-db-copy-tf-${local.region}" })
}

resource "aws_kms_alias" "copies" {
  count = local.db_network ? 1 : 0

  name          = "alias/${local.name_prefix}streamsec-scanner-db-copy-tf-${local.region}"
  target_key_id = aws_kms_key.copies[0].key_id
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
