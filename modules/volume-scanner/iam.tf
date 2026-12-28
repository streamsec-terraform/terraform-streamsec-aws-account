locals {
  # Split per workload kind so workload_kinds = "ecs" does not also grant
  # account-wide Lambda read access, and vice versa. Only ECR is shared.
  workload_lambda_statements = [
    {
      Sid      = "WorkloadLambdaList"
      Effect   = "Allow"
      Action   = ["lambda:ListFunctions"]
      Resource = "*"
    },
    {
      Sid    = "WorkloadLambdaGet"
      Effect = "Allow"
      Action = [
        "lambda:GetFunction",
        "lambda:GetLayerVersion",
      ]
      # Layers are deliberately not account-scoped: AWS-published and org-shared
      # layers live elsewhere and their own resource policy authorises the read.
      Resource = [
        "arn:${local.partition}:lambda:${local.region}:${local.account_id}:function:*",
        "arn:${local.partition}:lambda:*:*:layer:*:*",
      ]
    },
  ]

  workload_ecs_statements = [
    {
      Sid    = "WorkloadEcsDiscovery"
      Effect = "Allow"
      Action = [
        "ecs:ListClusters",
        "ecs:ListTasks",
        "ecs:DescribeTasks",
        "ecs:DescribeTaskDefinition",
      ]
      Resource = "*"
    },
  ]

  workload_image_statements = [
    {
      Sid      = "WorkloadImageAuth"
      Effect   = "Allow"
      Action   = ["ecr:GetAuthorizationToken"]
      Resource = "*"
    },
    {
      Sid    = "WorkloadImagePull"
      Effect = "Allow"
      Action = [
        "ecr:BatchGetImage",
        "ecr:GetDownloadUrlForLayer",
      ]
      Resource = "arn:${local.partition}:ecr:*:*:repository/*"
    },
    {
      Sid      = "ImagesAtRestList"
      Effect   = "Allow"
      Action   = ["ecr:DescribeRepositories", "ecr:DescribeImages"]
      Resource = "arn:${local.partition}:ecr:*:*:repository/*"
    },
  ]

  # kms:ViaService is ec2.<region> only, matching the CloudFormation template.
  # aws-cn service principals end .amazonaws.com.cn.
  kms_endpoint_suffix = local.partition == "aws-cn" ? "amazonaws.com.cn" : "amazonaws.com"

  kms_via_services = ["ec2.${local.region}.${local.kms_endpoint_suffix}"]

  # Only needed for customer-managed CMKs, whose key policy delegates to IAM;
  # the aws/ebs key grants account principals directly. Missing, scans find zero.
  kms_statements = [
    {
      Sid      = "ReadEncryptedVolumes"
      Effect   = "Allow"
      Action   = ["kms:Decrypt", "kms:DescribeKey"]
      Resource = var.kms_key_arns
      Condition = {
        StringEquals = { "kms:ViaService" = local.kms_via_services }
      }
    },
  ]

  # Shared by all three launchers (orchestrator, EventBridge, initial scan) so
  # they stay in lockstep. RunTask is not: they pass different ARN forms.
  pass_scanner_roles_statement = [
    {
      Sid    = "PassScannerRoles"
      Effect = "Allow"
      Action = "iam:PassRole"
      Resource = concat([
        aws_iam_role.task.arn,
        aws_iam_role.execution.arn,
      ], aws_iam_role.orchestrator[*].arn)
      # The orchestrator's role holds this grant itself: without the condition, code
      # execution in the container could pass these roles to any service.
      Condition = {
        StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" }
      }
    },
  ]

  # EventBridge and the initial-scan Lambda each start the orchestrator by one
  # exact revision ARN and launch nothing else.
  run_pinned_task_statement = [
    {
      Sid       = "RunScannerTask"
      Effect    = "Allow"
      Action    = "ecs:RunTask"
      Resource  = [aws_ecs_task_definition.this.arn]
      Condition = { ArnEquals = { "ecs:cluster" = aws_ecs_cluster.this.arn } }
    },
  ]

  # The orchestrator launches workers only: the revision-LESS worker
  # family ARN, the form main.tf hands it, and every revision of it, never its own
  # family. An orchestrator started before an upgrade names its own family and is
  # denied until the next cycle, rather than launching workers at its small size.
  run_family_task_statement = [
    {
      Sid       = "RunScannerTask"
      Effect    = "Allow"
      Action    = "ecs:RunTask"
      Resource  = local.orchestrator_run_task_resources
      Condition = { ArnEquals = { "ecs:cluster" = aws_ecs_cluster.this.arn } }
    },
  ]

  # Scan the accounts this hub covers through the role their access
  # stack or volume-scanner-access module creates. That role's trust also requires
  # this account, a role name matching *streamsec-ebs-scanner-tf-* and the hub's
  # external id. Always granted, as in the CloudFormation stack.
  spoke_access_statements = [
    {
      Sid      = "AssumeSpokeAccessRoles"
      Effect   = "Allow"
      Action   = "sts:AssumeRole"
      Resource = "arn:${local.partition}:iam::*:role/StreamScannerSpokeRole"
    },
  ]

  workload_statements = concat(
    # Filtered with a `for` rather than a ternary: a ternary's arms must unify to
    # one type, and an empty tuple cannot unify with a tuple of statements.
    [for statement in local.workload_lambda_statements : statement if local.scan_lambda_workloads],
    [for statement in local.workload_ecs_statements : statement if local.scan_ecs_workloads],
    [for statement in local.workload_image_statements : statement if local.scan_workloads],
  )
}

################################################################################
# Scanner Task Role
################################################################################

resource "aws_iam_role" "task" {
  # Spoke roles trust this name by pattern (*streamsec-ebs-scanner-tf-*): renaming it
  # locks the hub out of every account it scans.
  name = "${local.regional_name}-task-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "ecs-tasks.amazonaws.com" }
        Action    = "sts:AssumeRole"
        # SourceAccount closes the cross-account confused-deputy case; ECS does
        # not expose a narrower aws:SourceArn at AssumeRole time.
        Condition = {
          StringEquals = { "aws:SourceAccount" = local.account_id }
        }
      }
    ]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "task" {
  name = "EBSScannerPolicy"
  role = aws_iam_role.task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      # Describe* cannot be resource-scoped in IAM; read-only metadata only.
      {
        Sid    = "Discover"
        Effect = "Allow"
        Action = [
          "ec2:DescribeInstances",
          "ec2:DescribeVolumes",
          "ec2:DescribeSnapshots",
          "ec2:DescribeImages",
        ]
        Resource = "*"
      },
      # CreateSnapshot is evaluated against both the volume and the new snapshot,
      # and aws:RequestTag/* matches only the snapshot side — keep them split.
      {
        Sid      = "CreateSnapshotOnVolume"
        Effect   = "Allow"
        Action   = "ec2:CreateSnapshot"
        Resource = "arn:${local.partition}:ec2:${local.region}:${local.account_id}:volume/*"
      },
      # The snapshot ARN account field is deliberately EMPTY — pinning it fails
      # every scan with UnauthorizedOperation.
      {
        Sid      = "CreateTaggedSnapshot"
        Effect   = "Allow"
        Action   = "ec2:CreateSnapshot"
        Resource = "arn:${local.partition}:ec2:${local.region}::snapshot/*"
        Condition = {
          StringEquals = {
            "aws:RequestTag/Purpose" = "ebs-package-collector"
          }
        }
      },
      {
        Sid      = "TagSnapshotsAtCreate"
        Effect   = "Allow"
        Action   = ["ec2:CreateTags"]
        Resource = "arn:${local.partition}:ec2:${local.region}::snapshot/*"
        Condition = {
          StringEquals = { "ec2:CreateAction" = "CreateSnapshot" }
        }
      },
      # After delivering an instance, a worker tags its snapshots with ScannedCycle, so a
      # shard that runs again (a Spot relaunch or a retry) skips it. That one key only.
      {
        Sid      = "MarkScannedSnapshots"
        Effect   = "Allow"
        Action   = ["ec2:CreateTags"]
        Resource = "arn:${local.partition}:ec2:${local.region}::snapshot/*"
        Condition = {
          StringEquals                = { "aws:ResourceTag/Purpose" = "ebs-package-collector" }
          "ForAllValues:StringEquals" = { "aws:TagKeys" = ["ScannedCycle"] }
          Null                        = { "aws:TagKeys" = "false" }
        }
      },
      {
        Sid    = "ReadAndDeleteOwnSnapshots"
        Effect = "Allow"
        Action = [
          "ec2:DeleteSnapshot",
          "ebs:ListSnapshotBlocks",
          "ebs:GetSnapshotBlock",
        ]
        Resource = "arn:${local.partition}:ec2:${local.region}::snapshot/*"
        Condition = {
          StringEquals = { "aws:ResourceTag/Purpose" = "ebs-package-collector" }
        }
      },
      ],
      # scan_images_at_rest: any snapshot, for AMI disks, backups included. Read only.
      [for statement in [{
        Sid      = "ReadAnySnapshot"
        Effect   = "Allow"
        Action   = ["ebs:ListSnapshotBlocks", "ebs:GetSnapshotBlock"]
        Resource = "arn:${local.partition}:ec2:${local.region}::snapshot/*"
      }] : statement if var.scan_images_at_rest],
      # Per-kind workload scanning; workload_kinds = "" detaches it entirely.
      local.workload_statements,
      [for statement in local.kms_statements : statement if var.scan_encrypted_volumes],
      local.spoke_access_statements,
    )
  })
}

# Kept out of the task role's inline policy to avoid a dependency cycle: the role
# would reference the task definition that already references it. On the orchestrator's
# role: the task role, which workers share, unless scan_data_stores gives it its own.
resource "aws_iam_role_policy" "orchestrator" {
  name = "OrchestratorFanOut"
  role = coalesce(one(aws_iam_role.orchestrator[*].id), aws_iam_role.task.id)

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(local.run_family_task_statement, local.pass_scanner_roles_statement, local.pass_data_task_role_statement, [
      {
        Sid       = "OrchestratorDescribeTasks"
        Effect    = "Allow"
        Action    = "ecs:DescribeTasks"
        Resource  = "*"
        Condition = { ArnEquals = { "ecs:cluster" = aws_ecs_cluster.this.arn } }
      },
      # ECS has no task timeout. The orchestrator stops a child past its
      # deadline, and at cycle start the tasks an earlier cycle left running. Only
      # in its own cluster, as in the CloudFormation stack.
      {
        Sid       = "OrchestratorStopStuckTasks"
        Effect    = "Allow"
        Action    = ["ecs:ListTasks", "ecs:StopTask"]
        Resource  = "*"
        Condition = { ArnEquals = { "ecs:cluster" = aws_ecs_cluster.this.arn } }
      },
    ])
  })

  # Its RunTask names the worker family from locals, so on an upgrade it would take the
  # old family away before either new revision registers. Waiting keeps a failed
  # registration on the old orchestrator, still allowed to launch its workers.
  depends_on = [aws_ecs_task_definition.this]

  # When scan_data_stores moves it to the orchestrator's role, the old copy stays until the new one lands.
  lifecycle {
    create_before_destroy = true
  }
}

################################################################################
# Scanner Execution Role — pulls the image and writes container logs
################################################################################

resource "aws_iam_role" "execution" {
  name = "${local.regional_name}-execution-role"

  assume_role_policy = jsonencode({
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

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# ECS resolves the task definition's `secrets` block with the EXECUTION role,
# not the task role.
resource "aws_iam_role_policy" "execution_secrets" {
  name = "ReadCollectionToken"
  role = aws_iam_role.execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = aws_secretsmanager_secret.collection_token.arn
      },
    ]
  })
}

################################################################################
# EventBridge Role — lets the daily rule launch the scanner task
################################################################################

resource "aws_iam_role" "events" {
  name = "${local.regional_name}-events-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "events.amazonaws.com" }
        Action    = "sts:AssumeRole"
        # Without this, any rule in the account could assume the role.
        Condition = {
          StringEquals = { "aws:SourceAccount" = local.account_id }
          ArnEquals    = { "aws:SourceArn" = aws_cloudwatch_event_rule.daily.arn }
        }
      }
    ]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "events" {
  name = "RunScannerTask"
  role = aws_iam_role.events.id

  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = concat(local.run_pinned_task_statement, local.pass_scanner_roles_statement)
  })
}

################################################################################
# Initial Scan Lambda Role
################################################################################

resource "aws_iam_role" "initial_scan" {
  count = var.trigger_initial_scan ? 1 : 0

  name = "${local.regional_name}-init-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "lambda.amazonaws.com" }
        Action    = "sts:AssumeRole"
        Condition = {
          StringEquals = { "aws:SourceAccount" = local.account_id }
          # This function only (a known string, so no cycle), qualified or not.
          ArnLike = { "aws:SourceArn" = [
            "arn:${local.partition}:lambda:${local.region}:${local.account_id}:function:${local.regional_name}-initial-scan",
            "arn:${local.partition}:lambda:${local.region}:${local.account_id}:function:${local.regional_name}-initial-scan:*",
          ] }
        }
      }
    ]
  })

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "initial_scan_basic" {
  count = var.trigger_initial_scan ? 1 : 0

  role       = aws_iam_role.initial_scan[0].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "initial_scan" {
  count = var.trigger_initial_scan ? 1 : 0

  name = "RunInitialScan"
  role = aws_iam_role.initial_scan[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(local.run_pinned_task_statement, local.pass_scanner_roles_statement, [
      {
        # Backs the guard against starting a second orchestrator.
        Sid       = "InitialScanCheckForRunningScan"
        Effect    = "Allow"
        Action    = "ecs:ListTasks"
        Resource  = "*"
        Condition = { ArnEquals = { "ecs:cluster" = aws_ecs_cluster.this.arn } }
      },
    ])
  })
}
