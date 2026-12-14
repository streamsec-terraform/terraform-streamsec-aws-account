# NOTE: `terraform test` on this file needs Terraform >= 1.7 (mock_provider),
# stricter than the module's own required_version. Plan/apply is unaffected.

# Mocks as in network.tftest.hcl (whose notes apply), plus the export set's ARNs.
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
      arn    = "arn:aws:kms:us-east-1:111111111111:key/export"
      key_id = "export"
    }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::streamsec-data-export-111111111111-us-east-1" }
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
      length(module.data_export) == 0,
      length(aws_iam_role_policy.data_stores) == 0,
      length(aws_iam_role.data_task) == 0,
      length(aws_iam_role.orchestrator) == 0,
      length(aws_iam_role_policy.data_plan) == 0,
      length(aws_vpc_endpoint.dynamodb) == 0,
    ])
    error_message = "With scan_data_stores unset, nothing of the data-store scan may be created."
  }

  assert {
    condition     = streamsec_aws_volume_scanner_ack.this.scan_data_stores == null
    error_message = "A default install's acknowledgement must send what it did before."
  }

  assert {
    condition = alltrue([
      for definition in [aws_ecs_task_definition.this, aws_ecs_task_definition.worker] :
      length(setintersection(
        [for e in jsondecode(definition.container_definitions)[0].environment : e.name],
        ["COLLECTOR_SCAN_DATA_STORES", "COLLECTOR_ECS_DATA_TASK_ROLE_ARN"],
      )) == 0
    ])
    error_message = "A default install's task definitions must not change."
  }
}

run "data_stores_on" {
  command = apply

  variables {
    scan_data_stores = true
  }

  assert {
    condition     = streamsec_aws_volume_scanner_ack.this.scan_data_stores == true
    error_message = "The acknowledgement must tell Stream Security the data permissions are in place."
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
      ["BucketRegions", "s3:GetBucketLocation", "arn:aws:s3:::*", { StringEquals = { "s3:ResourceAccount" = "111111111111" } }],
    ])
    error_message = "The task role may only list buckets and read their regions."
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
        "rds:DescribeDBSnapshots", "rds:DescribeDBClusterSnapshots", "rds:DescribeExportTasks", "rds:ListTagsForResource",
      ]]
      S3Read = ["Allow", [
        "s3:GetBucketLocation", "s3:GetBucketRequestPayment", "s3:GetBucketTagging",
        "s3:GetInventoryConfiguration", "s3:ListBucket", "s3:GetObject",
      ]]
      DynamoDBRead             = ["Allow", ["dynamodb:DescribeTable", "dynamodb:ListTagsOfResource", "dynamodb:Scan"]]
      DecryptDataStores        = ["Allow", "kms:Decrypt"]
      ExportAutomatedSnapshots = ["Allow", "rds:StartExportTask"]
      PassExportRole           = ["Allow", "iam:PassRole"]
      ExportKeyGrant           = ["Allow", "kms:CreateGrant"]
      ExportKeyDescribe        = ["Allow", "kms:DescribeKey"]
      SourceKeyGrant           = ["Allow", ["kms:CreateGrant", "kms:DescribeKey"]]
      CleanUpExports           = ["Allow", "s3:DeleteObject"]
      DenyOptedOutObjects      = ["Deny", "s3:GetObject"]
      DenyOptedOutStores       = ["Deny", ["s3:GetObject", "s3:ListBucket", "dynamodb:Scan", "rds:StartExportTask"]]
    })
    error_message = "The data policy's statements changed."
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => statement.Resource
      if contains(["DynamoDBRead", "ExportAutomatedSnapshots", "PassExportRole", "ExportKeyGrant", "CleanUpExports"], statement.Sid)
      }) == jsonencode({
      DynamoDBRead = "arn:aws:dynamodb:us-east-1:111111111111:table/*"
      ExportAutomatedSnapshots = [
        "arn:aws:rds:us-east-1:111111111111:snapshot:rds:*",
        "arn:aws:rds:us-east-1:111111111111:cluster-snapshot:rds:*",
      ]
      PassExportRole = module.data_export[0].role_arn
      ExportKeyGrant = module.data_export[0].key_arn
      CleanUpExports = "${module.data_export[0].bucket_arn}/*"
    })
    error_message = "Tables, snapshots and the export set must be this account's and Region's."
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => statement.Condition if statement.Effect == "Deny"
      }) == jsonencode({
      DenyOptedOutObjects = { StringEqualsIgnoreCase = { "s3:ExistingObjectTag/streamsec:data-scan" = "off" } }
      DenyOptedOutStores  = { StringEqualsIgnoreCase = { "aws:ResourceTag/streamsec:data-scan" = "off" } }
    })
    error_message = "The opt-out tag is streamsec:data-scan = off, on objects and on stores."
  }

  assert {
    condition = jsonencode({
      for statement in jsondecode(aws_iam_role_policy.data_stores[0].policy).Statement :
      statement.Sid => statement.Condition
      if contains(["S3Read", "PassExportRole", "ExportKeyGrant"], statement.Sid)
      }) == jsonencode({
      S3Read         = { StringEquals = { "s3:ResourceAccount" = "111111111111" } }
      PassExportRole = { StringEquals = { "iam:PassedToService" = ["rds.amazonaws.com", "export.rds.amazonaws.com"] } }
      ExportKeyGrant = { Bool = { "kms:GrantIsForAWSResource" = "true" } }
    })
    error_message = "S3 reads stay in this account, and only RDS gets the export role and a grant on its key."
  }

  assert {
    condition     = module.data_export[0].bucket_name == "streamsec-data-export-111111111111-us-east-1"
    error_message = "The export bucket must have the name the scanner looks for."
  }

  assert {
    condition     = aws_vpc_endpoint.dynamodb[0].route_table_ids == toset([aws_route_table.private[0].id])
    error_message = "Table scans must reach DynamoDB through a gateway endpoint on the scanner's subnet."
  }

  assert {
    condition     = output.data_stores_s3_route == null
    error_message = "In the module's own VPC there is no S3 route to report: it has the S3 endpoint."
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
