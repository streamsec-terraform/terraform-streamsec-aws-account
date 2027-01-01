# NOTE: `terraform test` on this file needs Terraform >= 1.7 (mock_provider),
# stricter than the module's own required_version. Plan/apply is unaffected.

# Mocks as in network.tftest.hcl (whose notes apply).
mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111111111111:role/mock-scanner-role" }
  }
  # Needed by the `command = apply` runs below: the provider validates these as
  # ARNs, and a generated placeholder fails with "invalid prefix".
  mock_resource "aws_ecs_cluster" {
    defaults = { arn = "arn:aws:ecs:us-east-1:111111111111:cluster/mock-scanner" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-east-1:111111111111:task-definition/streamsec-ebs-scanner-tf:1" }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn    = "arn:aws:kms:us-east-1:111111111111:key/00000000-0000-0000-0000-000000000000"
      key_id = "00000000-0000-0000-0000-000000000000"
    }
  }
  mock_data "aws_prefix_list" {
    defaults = { id = "pl-s3" }
  }
  mock_data "aws_region" {
    defaults = { region = "us-east-1" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111111111111" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  # No CloudFormation-deployed scanner in the region unless a run overrides this.
  mock_data "aws_ecs_clusters" {
    defaults = { cluster_arns = [] }
  }
  # The service name is resolved rather than built from a string, so that aws-cn's
  # "cn." prefix is handled and a missing service fails at plan.
  mock_data "aws_vpc_endpoint_service" {
    defaults = {
      service_name       = "com.amazonaws.us-east-1.resolved"
      availability_zones = ["us-east-1a", "us-east-1b"]
    }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-1a", "us-east-1b"] }
  }
  mock_data "aws_subnet" {
    defaults = {
      id                = "subnet-mocked"
      vpc_id            = "vpc-scanner"
      cidr_block        = "10.0.0.0/24"
      availability_zone = "us-east-1a"
    }
  }
  # DNS support ON by default; a run overrides it to prove the check fires.
  mock_data "aws_vpc" {
    defaults = {
      enable_dns_support   = true
      enable_dns_hostnames = true
    }
  }
  mock_data "aws_route_tables" {
    defaults = { ids = ["rtb-explicit"] }
  }
  mock_data "aws_route_table" {
    defaults = {
      routes = [{
        cidr_block                 = "0.0.0.0/0"
        destination_prefix_list_id = ""
        nat_gateway_id             = "nat-abc123"
        gateway_id                 = ""
        transit_gateway_id         = ""
        vpc_endpoint_id            = ""
        network_interface_id       = ""
        instance_id                = ""
        core_network_arn           = ""
        local_gateway_id           = ""
      }]
    }
  }
}

mock_provider "streamsec" {
  mock_data "streamsec_host" {
    defaults = { url = "https://acme.streamsec.io" }
  }
  mock_data "streamsec_aws_account" {
    defaults = {
      cloud_account_id           = "111111111111"
      streamsec_collection_token = "collection-token"
    }
  }
}

override_resource {
  target = aws_iam_role.task
  values = { arn = "arn:aws:iam::111111111111:role/streamsec-ebs-scanner-tf-us-east-1-task-role" }
}

override_resource {
  target = aws_iam_role.orchestrator
  values = { arn = "arn:aws:iam::111111111111:role/streamsec-ebs-scanner-tf-us-east-1-orch-task-role" }
}

override_resource {
  target = aws_iam_role.data_task
  values = { arn = "arn:aws:iam::111111111111:role/streamsec-ebs-scanner-tf-us-east-1-data-task-role" }
}

mock_provider "archive" {}

# time_sleep would really wait in the apply runs.
mock_provider "time" {}

variables {
  customer_id = "customer-abc"
}

run "data_stores_are_off_by_default" {
  command = apply

  assert {
    condition = alltrue([
      length(aws_iam_role_policy.data_stores) == 0,
      length(aws_iam_role.data_task) == 0,
      length(aws_iam_role.orchestrator) == 0,
      length(aws_iam_role_policy.data_plan) == 0,
      length(aws_vpc_endpoint.dynamodb) == 0,
      length(aws_security_group.data) == 0,
      length(aws_vpc_ipv4_cidr_block_association.db) == 0,
      length(aws_subnet.db) == 0,
      length(aws_db_subnet_group.copies) == 0,
      length(aws_security_group.copies) == 0,
      length(aws_kms_key.copies) == 0,
      length(aws_kms_alias.copies) == 0,
    ])
    error_message = "With scan_data_stores unset, nothing of the data-store scan may be created."
  }

  assert {
    condition     = streamsec_aws_volume_scanner_ack.this.scan_data_stores == null && streamsec_aws_volume_scanner_ack.this.data_store_types == null
    error_message = "A default install's acknowledgement must send what it did before."
  }

  assert {
    condition = alltrue([
      for definition in [aws_ecs_task_definition.this, aws_ecs_task_definition.worker] :
      length(setintersection(
        [for e in jsondecode(definition.container_definitions)[0].environment : e.name],
        ["COLLECTOR_SCAN_DATA_STORES", "COLLECTOR_ECS_DATA_TASK_ROLE_ARN", "COLLECTOR_ECS_DATA_SECURITY_GROUP_ID", "COLLECTOR_DB_SUBNET_GROUP", "COLLECTOR_DB_SECURITY_GROUP_ID", "COLLECTOR_DB_COPY_KEY"],
      )) == 0
    ])
    error_message = "A default install's task definitions must not change."
  }

  assert {
    condition = alltrue([
      aws_ecs_task_definition.this.task_role_arn == aws_iam_role.task.arn,
      aws_iam_role_policy.orchestrator.role == aws_iam_role.task.id,
      !strcontains(aws_iam_role_policy.orchestrator.policy, "PassDataTaskRole"),
      length(aws_iam_policy.data_exclusions) == 0,
      length(aws_iam_role_policy.orchestrator_scan) == 0,
      length(aws_iam_role_policy.data_task_spokes) == 0,
    ])
    error_message = "A default install keeps its task role and fan-out policy, and adds no data policy."
  }
}

run "data_stores_on" {
  command = apply

  variables {
    scan_data_stores = true
  }

  assert {
    condition = alltrue([
      streamsec_aws_volume_scanner_ack.this.scan_data_stores == true,
      streamsec_aws_volume_scanner_ack.this.data_store_types == toset(["s3", "dynamodb", "rds"]),
    ])
    error_message = "The acknowledgement must tell Stream Security the data permissions are in place, for every store type by default."
  }

  assert {
    condition = alltrue([
      for definition in [aws_ecs_task_definition.this, aws_ecs_task_definition.worker] :
      contains([for e in jsondecode(definition.container_definitions)[0].environment : "${e.name}=${e.value}"], "COLLECTOR_SCAN_DATA_STORES=true")
    ])
    error_message = "Both the orchestrator and the workers must be told to scan data stores."
  }

  # Only data children read data: they run as their own role, which only the orchestrator passes.
  assert {
    condition = alltrue([
      aws_iam_role_policy.data_stores[0].role == aws_iam_role.data_task[0].id,
      contains(
        [for e in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].environment : "${e.name}=${e.value}"],
        "COLLECTOR_ECS_DATA_TASK_ROLE_ARN=${aws_iam_role.data_task[0].arn}",
      ),
      startswith(aws_iam_role.data_task[0].name, "streamsec-ebs-scanner-tf-"),
    ])
    error_message = "The data policy belongs to the data task role, and the orchestrator must launch data children as it."
  }

  # Volume children keep the task role, which can't start a data child: fan-out is the orchestrator's.
  assert {
    condition = alltrue([
      aws_ecs_task_definition.worker.task_role_arn == aws_iam_role.task.arn,
      aws_ecs_task_definition.this.task_role_arn == aws_iam_role.orchestrator[0].arn,
      aws_iam_role_policy.orchestrator_scan[0].policy == aws_iam_role_policy.task.policy,
      aws_iam_role_policy.orchestrator_scan[0].role == aws_iam_role.orchestrator[0].id,
      aws_iam_role_policy.orchestrator.role == aws_iam_role.orchestrator[0].id,
      aws_iam_role_policy.data_plan[0].role == aws_iam_role.orchestrator[0].id,
      aws_iam_role.orchestrator[0].name == "streamsec-ebs-scanner-tf-us-east-1-orch-task-role",
      contains(jsondecode(aws_iam_role_policy.events.policy).Statement[1].Resource, aws_iam_role.orchestrator[0].arn),
    ])
    error_message = "The orchestrator must run as its own role, alone holding fan-out and bucket listing; workers keep the task role."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.data_task_spokes[0].policy).Statement == [{
      Sid      = "AssumeSpokeDataRoles"
      Effect   = "Allow"
      Action   = "sts:AssumeRole"
      Resource = "arn:aws:iam::*:role/StreamScannerSpokeDataRole"
    }]
    error_message = "In a hub, data children may assume only the spokes' data role."
  }

  assert {
    condition = jsonencode([
      for statement in jsondecode(aws_iam_role_policy.data_plan[0].policy).Statement :
      [statement.Sid, statement.Action, statement.Resource, try(statement.Condition, null)]
      ]) == jsonencode([
      ["ListBuckets", "s3:ListAllMyBuckets", "*", null],
      ["ListTables", "dynamodb:ListTables", "*", null],
      ["BucketRegions", "s3:GetBucketLocation", "arn:aws:s3:::*", { StringEquals = { "s3:ResourceAccount" = "111111111111" } }],
    ])
    error_message = "The orchestrator may only list buckets and tables and read bucket regions."
  }

  assert {
    condition = alltrue([
      for policy in [aws_iam_role_policy.orchestrator.policy, aws_iam_role_policy.events.policy, aws_iam_role_policy.initial_scan[0].policy] :
      contains(flatten([
        for s in jsondecode(policy).Statement : flatten([s.Resource]) if contains(flatten([s.Action]), "iam:PassRole")
      ]), aws_iam_role.data_task[0].arn) == (policy == aws_iam_role_policy.orchestrator.policy)
    ])
    error_message = "Only the orchestrator may pass the data task role."
  }

  # Pinned: any new grant here is a change to review.
  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => [statement.Effect, statement.Action]
      }) == jsonencode({
      DataStoresList = ["Allow", [
        "s3:ListAllMyBuckets", "dynamodb:ListTables", "rds:DescribeDBInstances", "rds:DescribeDBClusters",
        "rds:DescribeDBSnapshots", "rds:DescribeDBClusterSnapshots", "rds:DescribeOrderableDBInstanceOptions", "rds:ListTagsForResource",
      ]]
      S3Read = ["Allow", [
        "s3:GetBucketLocation", "s3:GetBucketRequestPayment", "s3:GetBucketTagging",
        "s3:GetInventoryConfiguration", "s3:ListBucket", "s3:GetObject",
      ]]
      DynamoDBRead       = ["Allow", ["dynamodb:DescribeTable", "dynamodb:ListTagsOfResource", "dynamodb:Scan"]]
      DecryptDataStores  = ["Allow", "kms:Decrypt"]
      RestoreCopies      = ["Allow", ["rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot", "rds:CreateDBInstance", "rds:AddTagsToResource"]]
      RestoreFromSources = ["Allow", ["rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot", "rds:CreateDBInstance"]]
      RestoreFromCovered = ["Allow", ["rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot"]]
      ChangeOwnCopies    = ["Allow", ["rds:ModifyDBInstance", "rds:ModifyDBCluster", "rds:DeleteDBInstance", "rds:DeleteDBCluster"]]
      CopyKeyUse         = ["Allow", ["kms:Decrypt", "kms:DescribeKey", "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*"]]
      CopyKeyGrant       = ["Allow", "kms:CreateGrant"]
      SourceKeyGrant     = ["Allow", "kms:CreateGrant"]
      SourceKeyDescribe  = ["Allow", "kms:DescribeKey"]
      RdsServiceRole     = ["Allow", "iam:CreateServiceLinkedRole"]
    })
    error_message = "The data policy's statements changed."
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => statement.Resource
      if contains(["DynamoDBRead", "RestoreCopies", "RestoreFromSources", "RestoreFromCovered", "ChangeOwnCopies", "CopyKeyUse", "CopyKeyGrant"], statement.Sid)
      }) == jsonencode({
      DynamoDBRead = "arn:aws:dynamodb:us-east-1:111111111111:table/*"
      RestoreCopies = [
        "arn:aws:rds:us-east-1:111111111111:db:stream-scan-?????????-??????????*",
        "arn:aws:rds:us-east-1:111111111111:cluster:stream-scan-?????????-??????????*",
      ]
      RestoreFromSources = [
        "arn:aws:rds:us-east-1:111111111111:snapshot:rds:*",
        "arn:aws:rds:us-east-1:111111111111:cluster-snapshot:rds:*",
        "arn:aws:rds:us-east-1:111111111111:subgrp:streamsec-scanner-db-tf-us-east-1",
        "arn:aws:rds:us-east-1:111111111111:og:*",
        "arn:aws:rds:us-east-1:111111111111:pg:*",
        "arn:aws:rds:us-east-1:111111111111:cluster-pg:*",
      ]
      RestoreFromCovered = [
        "arn:aws:rds:us-east-1:*:snapshot:stream-scan-?????????-??????????",
        "arn:aws:rds:us-east-1:*:cluster-snapshot:stream-scan-?????????-??????????",
        "arn:aws:rds:us-east-1:*:og:*",
      ]
      ChangeOwnCopies = [
        "arn:aws:rds:us-east-1:111111111111:db:stream-scan-?????????-??????????*",
        "arn:aws:rds:us-east-1:111111111111:cluster:stream-scan-?????????-??????????*",
      ]
      CopyKeyUse   = aws_kms_key.copies[0].arn
      CopyKeyGrant = aws_kms_key.copies[0].arn
    })
    error_message = "Tables, snapshots and the copies' subnet group must be this account's and Region's, covered accounts' shared copies only the scanner's names, and the copy key only this module's."
  }

  assert {
    condition     = !strcontains(aws_iam_role_policy.data_stores[0].policy, "stream-data-scan")
    error_message = "No store is denied by tag: Stream Security's data settings choose what is read."
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => statement.Condition
      if contains(["S3Read", "RestoreCopies", "ChangeOwnCopies", "CopyKeyUse", "CopyKeyGrant"], statement.Sid)
      }) == jsonencode({
      S3Read = { StringEquals = { "s3:ResourceAccount" = "111111111111", "aws:RequestedRegion" = "us-east-1" } }
      RestoreCopies = {
        StringEquals                = { "aws:RequestTag/streamsec:scanner-copy" = "true" }
        "ForAllValues:StringEquals" = { "aws:TagKeys" = ["streamsec:scanner-copy", "streamsec:scanner-source"] }
      }
      ChangeOwnCopies = { StringEquals = { "aws:ResourceTag/streamsec:scanner-copy" = "true" } }
      CopyKeyUse      = { StringEquals = { "kms:ViaService" = "rds.us-east-1.amazonaws.com" } }
      CopyKeyGrant = {
        StringEquals = { "kms:ViaService" = "rds.us-east-1.amazonaws.com" }
        Bool         = { "kms:GrantIsForAWSResource" = "true" }
      }
    })
    error_message = "S3 reads stay in this account and Region; a copy must be tagged as the scanner's when made, and only such copies changed or deleted; the copy key only through RDS."
  }

  # IAM counts the policies with the partition and Region resolved: aws-us-gov is 7 characters
  # longer, the longest Region 5 more than us-east-1, and a resource_prefix up to 9 more.
  assert {
    condition = (
      length(aws_iam_role_policy.data_stores[0].policy) + length(aws_iam_role_policy.data_task_spokes[0].policy)
      + 12 * length(regexall("arn:aws:", "${aws_iam_role_policy.data_stores[0].policy}${aws_iam_role_policy.data_task_spokes[0].policy}")) + 9
    ) <= 10240
    error_message = "The data task role's inline policies must fit IAM's 10,240 characters in any partition and Region."
  }

  assert {
    condition = alltrue([
      for definition in [aws_ecs_task_definition.this, aws_ecs_task_definition.worker] :
      length(setintersection(
        [for e in jsondecode(definition.container_definitions)[0].environment : "${e.name}=${e.value}"],
        [
          "COLLECTOR_DB_SUBNET_GROUP=streamsec-scanner-db-tf-us-east-1",
          "COLLECTOR_DB_SECURITY_GROUP_ID=${aws_security_group.copies[0].id}",
          "COLLECTOR_DB_COPY_KEY=${aws_kms_key.copies[0].arn}",
        ],
      )) == 3
    ])
    error_message = "Both task definitions must name the copies' subnet group, security group and copy key."
  }

  assert {
    condition = alltrue([
      aws_kms_key.copies[0].enable_key_rotation,
      aws_kms_alias.copies[0].name == "alias/streamsec-scanner-db-copy-tf-us-east-1",
      aws_kms_alias.copies[0].target_key_id == aws_kms_key.copies[0].key_id,
    ])
    error_message = "The copy key rotates and is named with the module's -tf marker and the Region."
  }

  # Pinned: covered accounts' data roles use the copy key only through RDS here.
  assert {
    condition = jsonencode(jsondecode(aws_kms_key.copies[0].policy).Statement) == jsonencode([
      {
        Sid       = "ThisAccount"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::111111111111:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "SpokeDataRoles"
        Effect    = "Allow"
        Principal = { AWS = "*" }
        Action    = ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"]
        Resource  = "*"
        Condition = {
          ArnLike      = { "aws:PrincipalArn" = "arn:aws:iam::*:role/StreamScannerSpokeDataRole" }
          StringEquals = { "kms:ViaService" = "rds.us-east-1.amazonaws.com" }
        }
      },
      {
        Sid       = "SpokeDataRoleGrants"
        Effect    = "Allow"
        Principal = { AWS = "*" }
        Action    = "kms:CreateGrant"
        Resource  = "*"
        Condition = {
          ArnLike      = { "aws:PrincipalArn" = "arn:aws:iam::*:role/StreamScannerSpokeDataRole" }
          StringEquals = { "kms:ViaService" = "rds.us-east-1.amazonaws.com" }
          Bool         = { "kms:GrantIsForAWSResource" = "true" }
        }
      },
    ])
    error_message = "The copy key's policy changed."
  }

  # The module's VPC gets a second block with one private subnet in each of two zones.
  assert {
    condition = alltrue([
      aws_vpc_ipv4_cidr_block_association.db[0].vpc_id == aws_vpc.this[0].id,
      aws_vpc_ipv4_cidr_block_association.db[0].cidr_block == "10.255.1.0/27",
      [for s in aws_subnet.db : s.cidr_block] == ["10.255.1.0/28", "10.255.1.16/28"],
      [for s in aws_subnet.db : s.availability_zone] == ["us-east-1a", "us-east-1b"],
      alltrue([for s in aws_subnet.db : s.vpc_id == aws_vpc.this[0].id && !s.map_public_ip_on_launch]),
      aws_db_subnet_group.copies[0].name == "streamsec-scanner-db-tf-us-east-1",
      aws_db_subnet_group.copies[0].subnet_ids == toset(aws_subnet.db[*].id),
      aws_vpc.this[0].cidr_block == "10.255.0.0/24",
    ])
    error_message = "Copies get a DB subnet group over two private subnets in a second CIDR, in two zones, leaving the VPC's own block as it was."
  }

  # No association: the copies' subnets use the main route table, which has no internet route.
  assert {
    condition = alltrue([
      aws_route_table_association.private[0].subnet_id == aws_subnet.private[0].id,
      aws_route_table_association.public[0].subnet_id == aws_subnet.public[0].id,
    ])
    error_message = "The scanner's own route table associations must be unchanged."
  }

  assert {
    condition = alltrue([
      aws_security_group.copies[0].name == "streamsec-scanner-db-copy-tf-us-east-1",
      aws_security_group.copies[0].vpc_id == aws_vpc.this[0].id,
      jsonencode({ for k, r in aws_vpc_security_group_ingress_rule.copies : k => [r.security_group_id, r.ip_protocol, r.from_port, r.to_port, r.referenced_security_group_id, r.cidr_ipv4] }) == jsonencode({
        mysql    = [aws_security_group.copies[0].id, "tcp", 3306, 3306, aws_security_group.data[0].id, null]
        postgres = [aws_security_group.copies[0].id, "tcp", 5432, 5432, aws_security_group.data[0].id, null]
      }),
      jsonencode({ for k, r in aws_vpc_security_group_egress_rule.data_copies : k => [r.security_group_id, r.ip_protocol, r.from_port, r.to_port, r.referenced_security_group_id, r.cidr_ipv4] }) == jsonencode({
        mysql    = [aws_security_group.data[0].id, "tcp", 3306, 3306, aws_security_group.copies[0].id, null]
        postgres = [aws_security_group.data[0].id, "tcp", 5432, 5432, aws_security_group.copies[0].id, null]
      }),
    ])
    error_message = "Copies admit only the data tasks' group on 3306 and 5432, and data tasks reach only the copies' group on those ports."
  }

  assert {
    condition     = aws_vpc_endpoint.dynamodb[0].route_table_ids == toset([aws_route_table.private[0].id])
    error_message = "Table scans must reach DynamoDB through a gateway endpoint on the scanner's subnet."
  }

  assert {
    condition     = output.data_stores_s3_route == null
    error_message = "In the module's own VPC there is no S3 route to report: it has the S3 endpoint."
  }

  assert {
    condition = alltrue(concat(
      [
        aws_security_group.data[0].vpc_id == aws_vpc.this[0].id,
        aws_vpc_security_group_egress_rule.data_https[0].security_group_id == aws_security_group.data[0].id,
        aws_vpc_security_group_egress_rule.data_https[0].ip_protocol == "tcp",
        aws_vpc_security_group_egress_rule.data_https[0].from_port == 443,
        aws_vpc_security_group_egress_rule.data_https[0].to_port == 443,
        length(aws_vpc_security_group_egress_rule.data_dns) == 0,
      ],
      [
        for definition in [aws_ecs_task_definition.this, aws_ecs_task_definition.worker] :
        contains(
          [for e in jsondecode(definition.container_definitions)[0].environment : "${e.name}=${e.value}"],
          "COLLECTOR_ECS_DATA_SECURITY_GROUP_ID=${aws_security_group.data[0].id}",
        )
      ],
    ))
    error_message = "Data children get their own group with HTTPS out, and both task definitions must name it."
  }
}

run "data_exclusions_are_denied_to_the_data_task_role" {
  command = plan

  variables {
    scan_data_stores = true
    data_exclusions  = ["*logs*", "Prod", "123456789012", "arn:aws:rds:us-east-1:111111111111:db:PG", "arn:aws:s3:::x"]
  }

  assert {
    condition     = length(aws_iam_policy.data_exclusions) == 1 && aws_iam_role_policy_attachment.data_exclusions[0].role == aws_iam_role.data_task[0].name
    error_message = "The exclusions must be one managed policy on the data task role."
  }

  assert {
    condition = alltrue([for s in jsondecode(aws_iam_policy.data_exclusions[0].policy).Statement : s.Effect == "Deny"]) && {
      for s in jsondecode(aws_iam_policy.data_exclusions[0].policy).Statement : s.Sid => s.Resource if s.Sid != "DenyExcludedAccountBuckets"
      } == {
      DenyExcludedBuckets   = ["arn:aws:s3:::*logs*", "arn:aws:s3:::Prod", "arn:aws:s3:::x"]
      DenyExcludedObjects   = ["arn:aws:s3:::Prod/*", "arn:aws:s3:::x/*"]
      DenyExcludedTables    = ["arn:aws:dynamodb:*:*:table/*logs*", "arn:aws:dynamodb:*:*:table/Prod", "arn:aws:dynamodb:*:*:table/Prod/*"]
      DenyExcludedSnapshots = ["arn:aws:rds:*:*:*snapshot:rds:*logs*-????-??-??-??-??", "arn:aws:rds:*:*:*snapshot:rds:prod-????-??-??-??-??", "arn:aws:rds:us-east-1:111111111111:snapshot:rds:pg-????-??-??-??-??"]
      DenyExcludedAccounts  = ["arn:aws:dynamodb:*:123456789012:*", "arn:aws:rds:*:123456789012:*", "arn:aws:iam::123456789012:role/*"]
    }
    error_message = "Each exclusion must be denied as its bucket, objects, table, snapshots or account; a wildcard's objects are left to the bucket deny; a table's indexes are denied with it; snapshot ids are lower case."
  }

  assert {
    condition = [
      for s in jsondecode(aws_iam_policy.data_exclusions[0].policy).Statement : s.Condition if s.Sid == "DenyExcludedAccountBuckets"
    ] == [{ StringEquals = { "s3:ResourceAccount" = ["123456789012"] } }]
    error_message = "An excluded account's buckets must be denied by the bucket's account."
  }

  assert {
    condition = jsonencode({
      for s in jsondecode(aws_iam_policy.data_exclusions[0].policy).Statement : s.Sid => s.Action
      if contains(["DenyExcludedSnapshots", "DenyExcludedAccounts"], s.Sid)
      }) == jsonencode({
      DenyExcludedAccounts  = ["dynamodb:Scan", "dynamodb:DescribeTable", "rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot", "sts:AssumeRole"]
      DenyExcludedSnapshots = ["rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot"]
    })
    error_message = "An excluded database's snapshots, and an excluded account's, must not be restored."
  }
}

run "data_exclusions_fit_their_policies_and_need_data_stores" {
  command = plan

  variables {
    scan_data_stores = true
    data_exclusions  = [for i in range(40) : format("%03d%s", i, join("", [for j in range(125) : "a"]))]
  }

  assert {
    # IAM counts the policy with the partition resolved; aws-us-gov is 7 characters longer.
    condition     = alltrue([for p in aws_iam_policy.data_exclusions : length(p.policy) + 7 * 25 <= 6144]) && length(aws_iam_policy.data_exclusions) <= 8
    error_message = "Every exclusion policy must fit a managed policy, and the role's attachments stay under its quota."
  }
}

run "data_exclusions_without_data_stores_add_nothing" {
  command = plan

  variables {
    data_exclusions = ["prod"]
  }

  assert {
    condition     = length(aws_iam_policy.data_exclusions) == 0
    error_message = "Without scan_data_stores there is no data task role to deny anything to."
  }
}

run "data_exclusions_refuse_what_iam_cant_hold" {
  command = plan

  variables {
    scan_data_stores = true
    data_exclusions  = ["a'b"]
  }

  expect_failures = [var.data_exclusions]
}

# covered_accounts_org_id: the copy key and shared-copy restores only for accounts in that organization.
run "covered_accounts_org_limits_the_copy_key_and_restores" {
  # apply: the data policy names the copy key's ARN, known only then.
  command = apply

  variables {
    scan_data_stores        = true
    covered_accounts_org_id = "o-a1b2c3d4e5"
  }

  assert {
    condition = alltrue(flatten([
      [for s in jsondecode(aws_kms_key.copies[0].policy).Statement : s.Condition.StringEquals == {
        "kms:ViaService"     = "rds.us-east-1.amazonaws.com"
        "aws:PrincipalOrgID" = "o-a1b2c3d4e5"
      } if s.Sid != "ThisAccount"],
      [for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      s.Condition == { StringEquals = { "aws:ResourceOrgID" = "o-a1b2c3d4e5" } } if s.Sid == "RestoreFromCovered"],
    ]))
    error_message = "With an organization, covered accounts' roles must be in it to use the copy key, and shared copies restored only from its accounts."
  }
}

run "without_a_covered_accounts_org_restores_have_no_org_condition" {
  command = apply

  variables {
    scan_data_stores = true
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement : !can(s.Condition) if s.Sid == "RestoreFromCovered"
    ])
    error_message = "Without an organization, shared copies are restored by the copy name alone."
  }
}

run "covered_accounts_org_must_be_an_organization_id" {
  command = plan

  variables {
    scan_data_stores        = true
    covered_accounts_org_id = "r-a1b2"
  }

  expect_failures = [var.covered_accounts_org_id]
}

run "public_ip_layout_adds_no_dynamodb_endpoint" {
  command = plan

  variables {
    scan_data_stores  = true
    scanner_public_ip = true
  }

  assert {
    condition     = length(aws_vpc_endpoint.dynamodb) == 0 && length(aws_iam_role.data_task) == 1
    error_message = "The public-IP layout has no NAT to bypass, so table scans get no endpoint."
  }

  assert {
    condition     = length(aws_security_group.data) == 1 && length(aws_vpc_security_group_egress_rule.data_dns) == 0
    error_message = "The public-IP layout's data children get the HTTPS-only group, with no DNS rule in the module's VPC."
  }

  # Copies need no NAT, so the public-IP layout gets them too.
  assert {
    condition     = length(aws_subnet.db) == 2 && length(aws_db_subnet_group.copies) == 1 && length(aws_security_group.copies) == 1
    error_message = "The public-IP layout must still give database copies their subnet group and security group."
  }
}

run "own_subnets_with_an_s3_gateway_route" {
  command = plan

  variables {
    scan_data_stores   = true
    create_scanner_vpc = false
    vpc_id             = "vpc-scanner"
    subnet_ids         = ["subnet-private-a"]
  }

  assert {
    condition     = length(aws_vpc_endpoint.dynamodb) == 0
    error_message = "No endpoint may be added to a VPC the module does not own."
  }

  assert {
    condition = alltrue([
      aws_security_group.data[0].vpc_id == "vpc-scanner",
      length(aws_vpc_security_group_egress_rule.data_https) == 1,
      { for k, r in aws_vpc_security_group_egress_rule.data_dns : k => [r.from_port, r.to_port, r.cidr_ipv4] } == {
        tcp = [53, 53, "0.0.0.0/0"]
        udp = [53, 53, "0.0.0.0/0"]
      },
    ])
    error_message = "In your own VPC, data children's group also allows DNS, since the VPC may use its own DNS servers."
  }

  assert {
    condition     = output.data_stores_s3_route == "Every subnet reaches S3 through a gateway endpoint."
    error_message = "A subnet whose route table routes S3's prefix list must be reported as fine."
  }

  # The mock answers any query, so the query itself is what is checked.
  assert {
    condition = jsonencode({ for f in data.aws_route_tables.byo_s3_route["0"].filter : f.name => f.values }) == jsonencode({
      "route-table-id"                   = [data.aws_route_table.byo_explicit["0"].id]
      "route.destination-prefix-list-id" = ["pl-s3"]
    })
    error_message = "The S3 route lookup must ask for the subnet's route table with a route to S3's prefix list."
  }
}

run "own_subnets_without_an_s3_gateway_route_are_reported_not_refused" {
  command = plan

  variables {
    scan_data_stores   = true
    create_scanner_vpc = false
    vpc_id             = "vpc-scanner"
    subnet_ids         = ["subnet-private-a", "subnet-private-b"]
  }

  override_data {
    target = data.aws_route_tables.byo_s3_route["1"]
    values = { ids = [] }
  }

  assert {
    condition     = startswith(output.data_stores_s3_route, "subnet-private-b: no S3 gateway endpoint in their route tables")
    error_message = "The subnet with no S3 gateway route must be named."
  }
}

# Two scanners in one account and Region each get their own subnet group and security group.
run "copies_network_follows_resource_prefix" {
  # apply: the data policy names the copy key's ARN, known only then.
  command = apply

  variables {
    scan_data_stores = true
    resource_prefix  = "TeamB1234"
  }

  override_data {
    target = data.aws_region.current
    values = { region = "ap-southeast-1" }
  }

  assert {
    condition = alltrue([
      aws_db_subnet_group.copies[0].name == "teamb1234-streamsec-scanner-db-tf-ap-southeast-1",
      aws_security_group.copies[0].name == "TeamB1234-streamsec-scanner-db-copy-tf-ap-southeast-1",
      contains(
        flatten([for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement : s.Resource if s.Sid == "RestoreFromSources"]),
        "arn:aws:rds:ap-southeast-1:111111111111:subgrp:teamb1234-streamsec-scanner-db-tf-ap-southeast-1",
      ),
      contains(
        flatten([for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement : s.Resource if s.Sid == "RestoreFromCovered"]),
        "arn:aws:rds:ap-southeast-1:*:snapshot:stream-scan-?????????-??????????",
      ),
      aws_kms_alias.copies[0].name == "alias/TeamB1234-streamsec-scanner-db-copy-tf-ap-southeast-1",
      alltrue([
        for s in jsondecode(aws_kms_key.copies[0].policy).Statement :
        s.Condition.StringEquals["kms:ViaService"] == "rds.ap-southeast-1.amazonaws.com" if s.Sid != "ThisAccount"
      ]),
    ])
    error_message = "The subnet group, in the lower case RDS keeps, the copies' security group and the copy key's alias must carry resource_prefix and the Region, and the policies must name that subnet group and Region."
  }
}

# data_store_types: only the chosen types' grants and resources.
run "without_rds_no_copies_network_and_no_database_grants" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = ["s3", "dynamodb"]
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => [statement.Effect, statement.Action]
      }) == jsonencode({
      DataStoresList = ["Allow", ["s3:ListAllMyBuckets", "dynamodb:ListTables"]]
      S3Read = ["Allow", [
        "s3:GetBucketLocation", "s3:GetBucketRequestPayment", "s3:GetBucketTagging",
        "s3:GetInventoryConfiguration", "s3:ListBucket", "s3:GetObject",
      ]]
      DynamoDBRead      = ["Allow", ["dynamodb:DescribeTable", "dynamodb:ListTagsOfResource", "dynamodb:Scan"]]
      DecryptDataStores = ["Allow", "kms:Decrypt"]
    })
    error_message = "Without rds, the data policy may grant nothing for databases."
  }

  assert {
    condition = alltrue([
      length(aws_vpc_ipv4_cidr_block_association.db) == 0,
      length(aws_subnet.db) == 0,
      length(aws_db_subnet_group.copies) == 0,
      length(aws_security_group.copies) == 0,
      length(aws_vpc_security_group_egress_rule.data_copies) == 0,
      length(aws_kms_key.copies) == 0,
      length(aws_kms_alias.copies) == 0,
      length(aws_vpc_endpoint.dynamodb) == 1,
      streamsec_aws_volume_scanner_ack.this.data_store_types == toset(["s3", "dynamodb"]),
    ])
    error_message = "Without rds, no network for database copies is created, and Stream Security is told the chosen types."
  }
}

run "s3_only_reads_no_tables" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = ["s3"]
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => [statement.Action, try(statement.Condition.StringEquals["kms:ViaService"], null)]
      if contains(["DataStoresList", "DecryptDataStores", "DynamoDBRead"], statement.Sid)
      }) == jsonencode({
      DataStoresList    = [["s3:ListAllMyBuckets"], null]
      DecryptDataStores = ["kms:Decrypt", ["s3.us-east-1.amazonaws.com"]]
    })
    error_message = "With s3 alone, tables may be neither listed, read nor decrypted."
  }

  assert {
    condition = alltrue([
      [for s in jsondecode(aws_iam_role_policy.data_plan[0].policy).Statement : s.Sid] == ["ListBuckets", "BucketRegions"],
      length(aws_vpc_endpoint.dynamodb) == 0,
    ])
    error_message = "With s3 alone, the orchestrator may not list tables and no DynamoDB endpoint is added."
  }

  # An install that reads no databases keeps its VPC as it was.
  assert {
    condition = alltrue([
      length(aws_vpc_ipv4_cidr_block_association.db) == 0,
      length(aws_subnet.db) == 0,
      length(aws_db_subnet_group.copies) == 0,
      length(aws_security_group.copies) == 0,
      length(aws_vpc_security_group_ingress_rule.copies) == 0,
      length(aws_vpc_security_group_egress_rule.data_copies) == 0,
      length(aws_vpc_security_group_egress_rule.data_https) == 1,
      length(aws_kms_key.copies) == 0,
    ])
    error_message = "With s3 alone, no network or key for database copies may be created."
  }
}

run "dynamodb_only_reads_no_buckets" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = ["dynamodb"]
  }

  assert {
    condition = alltrue([
      [for s in jsondecode(aws_iam_role_policy.data_plan[0].policy).Statement : s.Sid] == ["ListTables"],
      [for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement : s.Sid] == ["DataStoresList", "DynamoDBRead", "DecryptDataStores"],
      jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement[2].Condition.StringEquals["kms:ViaService"] == ["dynamodb.us-east-1.amazonaws.com"],
      length(aws_vpc_endpoint.dynamodb) == 1,
      length(aws_db_subnet_group.copies) == 0,
    ])
    error_message = "With dynamodb alone, only tables are listed, read and decrypted, through the DynamoDB endpoint."
  }
}

# Without db_subnet_ids there is nowhere to put a copy: databases are listed, not restored.
run "rds_in_own_vpc_without_db_subnets_lists_databases_only" {
  command = apply

  variables {
    scan_data_stores   = true
    data_store_types   = ["rds"]
    create_scanner_vpc = false
    vpc_id             = "vpc-scanner"
    subnet_ids         = ["subnet-private-a"]
  }

  assert {
    condition = alltrue([
      length(aws_vpc_ipv4_cidr_block_association.db) == 0,
      length(aws_subnet.db) == 0,
      length(aws_db_subnet_group.copies) == 0,
      length(aws_security_group.copies) == 0,
      length(aws_vpc_security_group_egress_rule.data_copies) == 0,
      length(data.aws_subnet.db) == 0,
      length(aws_kms_key.copies) == 0,
      length(aws_kms_alias.copies) == 0,
    ])
    error_message = "Without db_subnet_ids, no network or key for database copies may be created."
  }

  assert {
    condition = alltrue([
      [for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement : s.Sid] == ["DataStoresList", "SourceKeyGrant", "SourceKeyDescribe"],
      !anytrue([
        for e in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].environment : startswith(e.name, "COLLECTOR_DB_")
      ]),
    ])
    error_message = "Without db_subnet_ids, the data task role may not restore, and the scanner is told no subnet group."
  }

  assert {
    condition     = output.data_stores_s3_route == null
    error_message = "With rds alone nothing is read from S3, so the S3 route is not checked."
  }
}

# Your own VPC: the copies go in db_subnet_ids, which must span two zones of vpc_id.
run "own_vpc_db_subnets_make_the_copies_subnet_group" {
  command = apply

  variables {
    scan_data_stores   = true
    data_store_types   = ["rds"]
    create_scanner_vpc = false
    vpc_id             = "vpc-scanner"
    subnet_ids         = ["subnet-private-a"]
    db_subnet_ids      = ["subnet-db-a", " subnet-db-b "]
  }

  override_data {
    target = data.aws_subnet.db["1"]
    values = { id = "subnet-db-b", vpc_id = "vpc-scanner", availability_zone = "us-east-1b" }
  }

  assert {
    condition = alltrue([
      aws_db_subnet_group.copies[0].subnet_ids == toset(["subnet-db-a", "subnet-db-b"]),
      aws_security_group.copies[0].vpc_id == "vpc-scanner",
      length(aws_vpc_ipv4_cidr_block_association.db) == 0,
      length(aws_subnet.db) == 0,
      keys(data.aws_subnet.db) == ["0", "1"],
      contains(
        [for e in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].environment : "${e.name}=${e.value}"],
        "COLLECTOR_DB_SUBNET_GROUP=streamsec-scanner-db-tf-us-east-1",
      ),
      contains(
        [for e in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].environment : "${e.name}=${e.value}"],
        "COLLECTOR_DB_COPY_KEY=${aws_kms_key.copies[0].arn}",
      ),
      contains([for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement : s.Sid], "RestoreCopies"),
    ])
    error_message = "In your own VPC the copies' subnet group takes db_subnet_ids, trimmed, and the module adds no subnets or CIDR."
  }
}

run "own_vpc_db_subnets_in_one_zone_are_refused" {
  command = plan

  variables {
    scan_data_stores   = true
    create_scanner_vpc = false
    vpc_id             = "vpc-scanner"
    subnet_ids         = ["subnet-private-a"]
    db_subnet_ids      = ["subnet-db-a", "subnet-db-b"]
  }

  expect_failures = [aws_db_subnet_group.copies]
}

run "own_vpc_db_subnets_in_another_vpc_are_refused" {
  command = plan

  variables {
    scan_data_stores   = true
    create_scanner_vpc = false
    vpc_id             = "vpc-scanner"
    subnet_ids         = ["subnet-private-a"]
    db_subnet_ids      = ["subnet-db-a", "subnet-db-b"]
  }

  override_data {
    target = data.aws_subnet.db["1"]
    values = { id = "subnet-db-b", vpc_id = "vpc-other", availability_zone = "us-east-1b" }
  }

  expect_failures = [aws_db_subnet_group.copies]
}

# validate_subnet_egress = false: no lookups, so subnets made in the same apply still plan.
run "own_vpc_db_subnets_without_validation_are_not_looked_up" {
  command = plan

  variables {
    scan_data_stores       = true
    create_scanner_vpc     = false
    validate_subnet_egress = false
    vpc_id                 = "vpc-scanner"
    subnet_ids             = ["subnet-private-a"]
    db_subnet_ids          = ["subnet-db-a", "subnet-db-b"]
  }

  assert {
    condition     = length(data.aws_subnet.db) == 0 && aws_db_subnet_group.copies[0].subnet_ids == toset(["subnet-db-a", "subnet-db-b"])
    error_message = "With validation off, db_subnet_ids go to the subnet group unchecked."
  }
}

run "one_db_subnet_is_refused" {
  command = plan

  variables {
    scan_data_stores   = true
    create_scanner_vpc = false
    vpc_id             = "vpc-scanner"
    subnet_ids         = ["subnet-private-a"]
    db_subnet_ids      = ["subnet-db-a"]
  }

  expect_failures = [var.db_subnet_ids]
}

run "db_subnet_ids_with_the_modules_vpc_are_refused" {
  command = plan

  variables {
    scan_data_stores = true
    db_subnet_ids    = ["subnet-db-a", "subnet-db-b"]
  }

  expect_failures = [aws_db_subnet_group.copies]
}

run "scanner_db_cidr_overlapping_the_vpc_is_refused" {
  command = plan

  variables {
    scan_data_stores = true
    scanner_vpc_cidr = "10.255.0.0/16"
  }

  expect_failures = [aws_vpc_ipv4_cidr_block_association.db]
}

run "scanner_db_cidr_too_small_for_two_subnets_is_refused" {
  command = plan

  variables {
    scan_data_stores = true
    scanner_db_cidr  = "10.255.1.0/28"
  }

  expect_failures = [var.scanner_db_cidr]
}

run "wider_scanner_db_cidr_is_split_in_half" {
  command = plan

  variables {
    scan_data_stores = true
    scanner_db_cidr  = "100.64.0.0/24"
  }

  assert {
    condition     = [for s in aws_subnet.db : s.cidr_block] == ["100.64.0.0/25", "100.64.0.128/25"]
    error_message = "scanner_db_cidr must be split into two equal subnets."
  }
}

run "a_single_zone_region_refuses_database_copies" {
  command = plan

  variables {
    scan_data_stores = true
  }

  override_data {
    target = data.aws_availability_zones.available
    values = { names = ["us-east-1a"] }
  }

  expect_failures = [aws_subnet.db]
}

run "rds_only_reads_no_buckets_or_tables" {
  command = apply

  variables {
    scan_data_stores = true
    data_store_types = ["rds"]
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => [statement.Effect, statement.Action]
      }) == jsonencode({
      DataStoresList = ["Allow", [
        "rds:DescribeDBInstances", "rds:DescribeDBClusters", "rds:DescribeDBSnapshots",
        "rds:DescribeDBClusterSnapshots", "rds:DescribeOrderableDBInstanceOptions", "rds:ListTagsForResource",
      ]]
      RestoreCopies      = ["Allow", ["rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot", "rds:CreateDBInstance", "rds:AddTagsToResource"]]
      RestoreFromSources = ["Allow", ["rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot", "rds:CreateDBInstance"]]
      RestoreFromCovered = ["Allow", ["rds:RestoreDBInstanceFromDBSnapshot", "rds:RestoreDBClusterFromSnapshot"]]
      ChangeOwnCopies    = ["Allow", ["rds:ModifyDBInstance", "rds:ModifyDBCluster", "rds:DeleteDBInstance", "rds:DeleteDBCluster"]]
      CopyKeyUse         = ["Allow", ["kms:Decrypt", "kms:DescribeKey", "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*"]]
      CopyKeyGrant       = ["Allow", "kms:CreateGrant"]
      SourceKeyGrant     = ["Allow", "kms:CreateGrant"]
      SourceKeyDescribe  = ["Allow", "kms:DescribeKey"]
      RdsServiceRole     = ["Allow", "iam:CreateServiceLinkedRole"]
    })
    error_message = "With rds alone, buckets and tables may be neither listed nor read."
  }

  assert {
    condition = alltrue([
      length(aws_iam_role_policy.data_plan) == 0,
      length(aws_vpc_endpoint.dynamodb) == 0,
      length(aws_db_subnet_group.copies) == 1,
      contains([for e in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].environment : "${e.name}=${e.value}"], "COLLECTOR_DB_SUBNET_GROUP=streamsec-scanner-db-tf-us-east-1"),
    ])
    error_message = "With rds alone, the orchestrator gets no bucket or table listing, and the copies' subnet group is created and named to the scanner."
  }
}

run "kinesis_alone_reads_streams_only" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = ["kinesis"]
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => [statement.Action, statement.Resource, try(statement.Condition.StringEquals["kms:ViaService"], null)]
      }) == jsonencode({
      DataStoresList = [["kinesis:ListStreams"], "*", null]
      KinesisRead = [
        ["kinesis:DescribeStreamSummary", "kinesis:ListTagsForStream", "kinesis:ListShards", "kinesis:GetShardIterator", "kinesis:GetRecords"],
        "arn:aws:kinesis:us-east-1:111111111111:stream/*", null,
      ]
      DecryptDataStores = ["kms:Decrypt", "*", ["kinesis.us-east-1.amazonaws.com"]]
    })
    error_message = "With kinesis alone, the data task role may list and read this Region's streams in this account, decrypt only through Kinesis, and nothing else."
  }

  assert {
    condition = alltrue([
      [for s in jsondecode(aws_iam_role_policy.data_plan[0].policy).Statement : s.Sid] == ["ListStreams"],
      length(aws_vpc_endpoint.dynamodb) == 0,
      length(aws_db_subnet_group.copies) == 0,
      length(aws_kms_key.copies) == 0,
    ])
    error_message = "With kinesis alone, the orchestrator may only list streams, and no endpoint, copies network or key is added."
  }
}

run "kinesis_with_the_default_types" {
  command = apply

  variables {
    scan_data_stores = true
    data_store_types = ["s3", "dynamodb", "rds", "kinesis"]
  }

  assert {
    condition = alltrue([
      streamsec_aws_volume_scanner_ack.this.data_store_types == toset(["s3", "dynamodb", "rds", "kinesis"]),
      [for s in jsondecode(aws_iam_role_policy.data_plan[0].policy).Statement : s.Sid] == ["ListBuckets", "ListTables", "ListStreams", "BucketRegions"],
      contains([for s in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement : s.Sid], "KinesisRead"),
    ])
    error_message = "Kinesis adds its grants beside the other types', and the acknowledgement reports all four."
  }
}

run "the_default_types_grant_no_streams" {
  command = plan

  variables {
    scan_data_stores = true
    data_exclusions  = ["prod", "123456789012", "arn:aws:kinesis:us-east-1:111111111111:stream/orders"]
  }

  assert {
    condition = alltrue([
      !strcontains(aws_iam_role_policy.data_stores[0].policy, "kinesis"),
      !strcontains(aws_iam_role_policy.data_plan[0].policy, "kinesis"),
      !contains([for s in jsondecode(aws_iam_policy.data_exclusions[0].policy).Statement : s.Sid], "DenyExcludedStreams"),
      contains(flatten([for s in jsondecode(aws_iam_policy.data_exclusions[0].policy).Statement : s.Resource if s.Sid == "DenyExcludedArns"]), "arn:aws:kinesis:us-east-1:111111111111:stream/orders"),
    ])
    error_message = "Kinesis is read only when chosen, so a default install's policies, exclusions included, stay as they were."
  }
}

run "data_exclusions_with_kinesis_deny_streams" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = ["s3", "kinesis"]
    data_exclusions  = ["*logs*", "123456789012", "arn:aws:kinesis:us-east-1:111111111111:stream/orders"]
  }

  assert {
    condition = [
      for s in jsondecode(aws_iam_policy.data_exclusions[0].policy).Statement : [s.Action, s.Resource] if s.Sid == "DenyExcludedStreams"
      ] == [[
        ["kinesis:GetRecords", "kinesis:GetShardIterator", "kinesis:DescribeStreamSummary"],
        ["arn:aws:kinesis:*:*:stream/*logs*", "arn:aws:kinesis:*:123456789012:*", "arn:aws:kinesis:us-east-1:111111111111:stream/orders"],
    ]]
    error_message = "With kinesis chosen, a name denies that stream, an account its streams, and a stream ARN that stream."
  }

  assert {
    condition     = !contains(flatten([for s in jsondecode(aws_iam_policy.data_exclusions[0].policy).Statement : s.Resource if s.Sid == "DenyExcludedArns"]), "arn:aws:kinesis:us-east-1:111111111111:stream/orders")
    error_message = "A stream ARN is denied as a stream, not among the other ARNs."
  }
}

run "data_exclusions_with_kinesis_fit_their_policies" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = ["s3", "dynamodb", "rds", "kinesis"]
    data_exclusions  = [for i in range(40) : format("%03d%s", i, join("", [for j in range(125) : "a"]))]
  }

  assert {
    # Six values an entry with kinesis; IAM counts aws-us-gov, 7 characters longer, in each.
    condition     = alltrue([for p in aws_iam_policy.data_exclusions : length(p.policy) + 7 * 30 <= 6144]) && length(aws_iam_policy.data_exclusions) == 8
    error_message = "With kinesis, every exclusion policy must still fit a managed policy."
  }
}

run "data_store_types_refuses_an_unknown_type" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = ["s3", "ebs"]
  }

  expect_failures = [var.data_store_types]
}

run "data_store_types_refuses_none" {
  command = plan

  variables {
    scan_data_stores = true
    data_store_types = []
  }

  expect_failures = [var.data_store_types]
}

# A resource's ARN in data_exclusions is known only after apply; the plan must not need it.
run "an_exclusion_known_only_after_apply_still_plans" {
  command = plan

  module {
    source = "./tests/unknown_exclusion"
  }
}
