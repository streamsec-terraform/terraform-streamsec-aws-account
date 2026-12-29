data "aws_region" "current" {}
data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

# Plural: an empty list instead of an error on a miss; count waives the ecs:ListClusters need.
data "aws_ecs_clusters" "existing" {
  count = var.allow_cloudformation_coexistence ? 0 : 1
}

data "streamsec_host" "this" {}

data "streamsec_aws_account" "this" {
  cloud_account_id = data.aws_caller_identity.current.account_id
}

locals {
  # Reported to Stream by the install acknowledgement. Bump it with each release tag.
  module_version = "1.17.0"

  region     = data.aws_region.current.region
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  name_prefix = var.resource_prefix != "" ? "${var.resource_prefix}-" : ""

  # The "-tf" marker keeps these names off the ones the console CloudFormation stack hardcodes:
  # ecs:CreateCluster is an upsert, so an identical name silently adopts the live cluster.
  name          = "${local.name_prefix}streamsec-ebs-scanner-tf"
  regional_name = "${local.name}-${local.region}"

  # What the console's CloudFormation stack calls its cluster here; used only to detect it.
  cloudformation_cluster_name = "streamsec-ebs-scanner-${local.region}"

  # cluster_arns is null, not [], in an empty region; try() catches errors, not nulls.
  existing_cluster_arns = try(coalesce(data.aws_ecs_clusters.existing[0].cluster_arns, []), [])

  cloudformation_coexistence_error = <<-EOT
    Another Stream scanner is already running in ${local.region}: ${local.cloudformation_scanner_present ? "the console's CloudFormation stack (ECS cluster \"${local.cloudformation_cluster_name}\")" : "another instance of this module (${join(", ", local.other_tf_scanner_clusters)})"}. Both scan every volume and delete each other's snapshots tagged Purpose=ebs-package-collector.
    Remove that deployment, then apply. To run both deliberately, set allow_cloudformation_coexistence = true.${local.cloudformation_scanner_present ? "" : " After a resource_prefix rename the cluster above is your own previous one, which this name-based guard cannot tell apart: set the flag for that one apply, then unset it."}
  EOT

  # Maintenance apply: re-running the guard would lock an existing deployment out of destroy.
  already_installed = contains(local.existing_cluster_arns, "${local.cluster_arn_prefix}/${local.regional_name}")

  cloudformation_coexistence_ok = var.allow_cloudformation_coexistence || local.already_installed || (!local.cloudformation_scanner_present && !local.duplicate_scanner_present)

  cloudformation_scanner_present = length([
    for arn in local.existing_cluster_arns :
    arn if endswith(arn, "/${local.cloudformation_cluster_name}")
  ]) > 0

  # Another instance of this module here: snapshot cleanup is tag-scoped account-wide, so two
  # instances delete each other's snapshots. Case-insensitive; plan-time, so same-config misses.
  other_tf_scanner_clusters = [
    for arn in local.existing_cluster_arns : arn
    if length(regexall("(?i)/[a-z0-9-]*streamsec-ebs-scanner-tf-${local.region}$", arn)) > 0
    && lower(arn) != lower("${local.cluster_arn_prefix}/${local.regional_name}")
  ]

  cluster_arn_prefix        = "arn:${local.partition}:ecs:${local.region}:${local.account_id}:cluster"
  duplicate_scanner_present = length(local.other_tf_scanner_clusters) > 0

  api_url = trimsuffix(data.streamsec_host.this.url, "/")

  # First DNS label of a per-tenant host is the tenant; untrue behind a shared endpoint.
  derived_tenant_name = split(".", replace(replace(local.api_url, "https://", ""), "http://", ""))[0]
  tenant_name         = var.tenant_name != null ? trimspace(var.tenant_name) : local.derived_tenant_name

  stream_scan_url = "${local.api_url}/openapi/vulnerabilities/stream_scan/raw"

  # Trimmed: a value pasted with trailing whitespace passes the precondition and ships verbatim.
  customer_id = var.customer_id == null ? "" : trimspace(var.customer_id)

  # A pin swaps scanner_image's tag or digest; a registry port is followed by "/", so it stays.
  scanner_image = var.scanner_version == "latest" ? var.scanner_image : "${replace(replace(var.scanner_image, "/@.*$/", ""), "/:[^/:]+$/", "")}:${var.scanner_version}"

  workload_kind_list = [for kind in split(",", var.workload_kinds) : trimspace(kind) if trimspace(kind) != ""]
  scan_workloads     = length(local.workload_kind_list) > 0

  # Fargate allows only specific memory values per CPU size; the 256 row is irregular (no 1536).
  fargate_memory_values = {
    "256"   = [512, 1024, 2048]
    "512"   = range(1024, 4097, 1024)
    "1024"  = range(2048, 8193, 1024)
    "2048"  = range(4096, 16385, 1024)
    "4096"  = range(8192, 30721, 1024)
    "8192"  = range(16384, 61441, 4096)
    "16384" = range(32768, 122881, 8192)
  }

  task_memory_allowed   = local.fargate_memory_values[var.task_cpu]
  task_memory_number    = tonumber(var.task_memory)
  task_sizing_is_valid  = contains(local.task_memory_allowed, local.task_memory_number)
  scan_lambda_workloads = contains(local.workload_kind_list, "lambda")
  scan_ecs_workloads    = contains(local.workload_kind_list, "ecs")

  tags = merge(var.tags, {
    "streamsec:component" = "ebs-scanner"
    "streamsec:customer"  = local.customer_id
    "streamsec:region"    = local.region
  })

  # local.byo_vpc_id, not var.vpc_id — every consumer needs the trimmed value.
  scanner_vpc_id = var.create_scanner_vpc ? aws_vpc.this[0].id : local.byo_vpc_id

  # The public-IP layout: tasks in the public subnet, with no NAT, private subnet or endpoints.
  scanner_public_ip  = var.create_scanner_vpc && var.scanner_public_ip
  create_nat         = var.create_scanner_vpc && !var.scanner_public_ip
  scanner_subnet_ids = var.create_scanner_vpc ? [local.scanner_public_ip ? aws_subnet.public[0].id : aws_subnet.private[0].id] : local.byo_subnet_ids

  # In the module's NAT layout; the ebs opt-out applies to the interface endpoint only.
  create_ebs_endpoint = local.create_nat && coalesce(var.create_ebs_vpc_endpoint, true)
  create_s3_endpoint  = local.create_nat
  # In the supplied VPC, without private DNS: the scanner reaches it through AWS_ENDPOINT_URL_EBS.
  byo_ebs_endpoint = !var.create_scanner_vpc && var.create_ebs_vpc_endpoint == true
  ebs_endpoint     = local.create_ebs_endpoint || local.byo_ebs_endpoint

  # The endpoint service is not offered in every AZ, so intersect rather than taking names[0].
  # Both layouts pick the same zone, so switching between them keeps the public subnet.
  ebs_az        = var.create_scanner_vpc && coalesce(var.create_ebs_vpc_endpoint, true)
  available_azs = var.create_scanner_vpc ? data.aws_availability_zones.available[0].names : []
  endpoint_azs  = local.ebs_endpoint || local.ebs_az ? data.aws_vpc_endpoint_service.ebs[0].availability_zones : []
  candidate_azs = local.ebs_az ? sort(tolist(setintersection(toset(local.available_azs), toset(local.endpoint_azs)))) : local.available_azs
  scanner_az    = var.create_scanner_vpc ? try(local.candidate_azs[0], local.available_azs[0]) : null

  # aws-cn VPC endpoint service names carry a "cn." prefix.
  vpc_endpoint_service_prefix = local.partition == "aws-cn" ? "cn." : ""

  scanner_public_subnet_cidr     = cidrsubnet(var.scanner_vpc_cidr, 1, 0)
  scanner_public_subnet_capacity = pow(2, 32 - tonumber(split("/", local.scanner_public_subnet_cidr)[1])) - 5
  scanner_private_subnet_cidr    = cidrsubnet(var.scanner_vpc_cidr, 1, 1)

  # One private IP per task, five reserved per subnet, plus an ENI for the EBS endpoint.
  scanner_private_subnet_capacity = pow(2, 32 - tonumber(split("/", local.scanner_private_subnet_cidr)[1])) - 5 - (local.create_ebs_endpoint ? 1 : 0)
  # Orchestrator + children + the workload child launched when workload_kinds is non-empty.
  # Workload-only launches no instance shards, so only the orchestrator and workload child.
  scanner_peak_task_count = (var.scan_workload_only ? 0 : var.max_concurrent_shards) + 1 + (local.scan_workloads ? 1 : 0)

  # Revision-less family ARNs: a launch runs the current ACTIVE revision, and no self-reference.
  task_definition_family_arn        = "arn:${local.partition}:ecs:${local.region}:${local.account_id}:task-definition/${local.name}"
  worker_name                       = "${local.name}-worker"
  worker_task_definition_family_arn = "arn:${local.partition}:ecs:${local.region}:${local.account_id}:task-definition/${local.worker_name}"

  # The orchestrator names the worker family without a revision; ECS resolves it to the newest.
  orchestrator_run_task_resources = [
    local.worker_task_definition_family_arn,
    "${local.worker_task_definition_family_arn}:*",
  ]

  # The CloudFormation stack's ScannerTaskSizes. The orchestrator only discovers
  # instances and waits on workers; task_cpu / task_memory size the workers.
  orchestrator_cpu    = "512"
  orchestrator_memory = "1024"

  # A worker's retry runs on-demand at this size: the stack's Retry (4096 / 16384), or the
  # worker's own when larger, so a shard that ran out of memory is never retried on less.
  retry_uses_worker_size = tonumber(var.task_cpu) >= 4096 && local.task_memory_number >= 16384
  retry_cpu              = local.retry_uses_worker_size ? var.task_cpu : "4096"
  retry_memory           = local.retry_uses_worker_size ? var.task_memory : "16384"

  # Two separate gates. byo_enabled feeds preconditions only, where unknown defers the check.
  # byo_validate feeds count/for_each, so it must be known at plan time: bool variables only.
  byo_vpc_id = var.vpc_id == null ? "" : trimspace(var.vpc_id)

  # Trimmed like vpc_id. NO `if` predicate: a for expression with a condition becomes wholly
  # unknown, breaking every BYO for_each; blank elements are rejected by variable validation.
  byo_subnet_ids = [for id in var.subnet_ids : trimspace(id)]
  byo_enabled    = !var.create_scanner_vpc && local.byo_vpc_id != "" && length(local.byo_subnet_ids) > 0
  byo_validate   = !var.create_scanner_vpc && var.validate_subnet_egress

  # Keyed by list index: for_each keys must be known at plan time and subnet ids often are not.
  byo_subnets = local.byo_validate ? { for index, subnet_id in local.byo_subnet_ids : tostring(index) => subnet_id } : {}

  byo_wrong_vpc_subnets = [
    for subnet in data.aws_subnet.byo : subnet.id
    if local.byo_vpc_id != "" && subnet.vpc_id != local.byo_vpc_id
  ]

  # "-" sentinel: an unused target is "" or null by provider version, and startswith(null) errors.
  byo_default_routes = {
    for key, route_table in data.aws_route_table.byo_explicit :
    key => [
      for route in route_table.routes : {
        cidr_block           = coalesce(route.cidr_block, "-")
        prefix_list_id       = coalesce(route.destination_prefix_list_id, "-")
        gateway_id           = coalesce(route.gateway_id, "-")
        nat_gateway_id       = coalesce(route.nat_gateway_id, "-")
        transit_gateway_id   = coalesce(route.transit_gateway_id, "-")
        network_interface_id = coalesce(route.network_interface_id, "-")
        instance_id          = coalesce(route.instance_id, "-")
        vpc_endpoint_id      = coalesce(route.vpc_endpoint_id, "-")
        core_network_arn     = coalesce(route.core_network_arn, "-")
        local_gateway_id     = coalesce(route.local_gateway_id, "-")
      }
      # Only a literal default route counts: a prefix-list route is usually the S3 endpoint.
      if coalesce(route.cidr_block, "-") == "0.0.0.0/0"
    ]
  }

  # Accepted egress: NAT gateway, transit gateway, NAT instance or appliance ENI, GWLB endpoint
  # (vpc_endpoint_id — an S3 gateway endpoint is gateway_id "vpce-", never egress), Cloud
  # WAN, Outposts local gateway, vgw-. No route state is exposed, so a blackholed route passes.
  byo_subnet_has_egress = {
    for key, routes in local.byo_default_routes :
    key => length([
      for route in routes : route
      if route.nat_gateway_id != "-" ||
      route.transit_gateway_id != "-" ||
      route.network_interface_id != "-" ||
      route.instance_id != "-" ||
      route.vpc_endpoint_id != "-" ||
      route.core_network_arn != "-" ||
      route.local_gateway_id != "-" ||
      startswith(route.gateway_id, "vgw-")
    ]) > 0
  }

  byo_subnet_igw_only = {
    for key, routes in local.byo_default_routes :
    key => !local.byo_subnet_has_egress[key] && length([
      for route in routes : route if startswith(route.gateway_id, "igw-")
    ]) > 0
  }

  # Wrong-VPC subnets excluded: their lookup falls back to the other VPC's main route table.
  byo_bad_subnets = [
    for key, subnet_id in local.byo_subnets :
    format("%s (%s)", subnet_id, local.byo_subnet_igw_only[key]
      ? "public subnet — 0.0.0.0/0 routes through an Internet Gateway, but the scanner task runs with no public IP"
    : "no 0.0.0.0/0 route to a NAT gateway, NAT instance, appliance ENI, VPC endpoint, Transit Gateway, virtual private gateway, Cloud WAN core network or Outposts local gateway")
    if !local.byo_subnet_has_egress[key] && !contains(local.byo_wrong_vpc_subnets, subnet_id)
  ]
}

# Secrets Manager keeps the token out of the task definition; state still holds it in plaintext.
# The coexistence gate is repeated here: this secret depends on neither the VPC nor the cluster.
resource "aws_secretsmanager_secret" "collection_token" {
  # name_prefix, not name: the provider appends a unique suffix on every create,
  # which is what makes create_before_destroy below safe. A fixed name — even
  # with a random suffix held in state — is identical on both sides of a
  # replacement, so the new secret collided with the old one
  # (ResourceExistsException). This also matches the CloudFormation template,
  # whose secret has no Name and takes a generated one.
  name_prefix             = "${local.name_prefix}${var.collection_token_secret_name}-${local.region}-"
  description             = "Stream Security volume scanner collection token"
  recovery_window_in_days = var.secret_recovery_window_days

  tags = local.tags

  lifecycle {
    # Replacement is ForceNew; without this the live secret is deleted first and
    # its name stays reserved for the recovery window.
    create_before_destroy = true

    precondition {
      condition     = local.cloudformation_coexistence_ok
      error_message = local.cloudformation_coexistence_error
    }
  }
}

resource "aws_secretsmanager_secret_version" "collection_token" {
  lifecycle {
    create_before_destroy = true
  }

  secret_id     = aws_secretsmanager_secret.collection_token.id
  secret_string = data.streamsec_aws_account.this.streamsec_collection_token
}

resource "aws_ecs_cluster" "this" {
  name = local.regional_name

  tags = local.tags

  lifecycle {
    precondition {
      condition     = local.cloudformation_coexistence_ok
      error_message = local.cloudformation_coexistence_error
    }
  }
}

# A worker's first attempt runs on Fargate Spot, its retries on Fargate. Every
# launch names its capacity, so no default strategy, as in the CloudFormation stack.
# In an account that never used ECS, CreateCluster also creates the ECS service-linked role,
# which takes a moment to work: attaching capacity providers before then fails with "Unable
# to assume the service linked role". The provider retries that only for the cluster itself,
# so wait once per cluster, as the CloudFormation stack waits for the role.
resource "time_sleep" "ecs_service_linked_role" {
  create_duration = "30s"

  triggers = {
    cluster_arn = aws_ecs_cluster.this.arn
  }
}

resource "aws_ecs_cluster_capacity_providers" "this" {
  cluster_name       = aws_ecs_cluster.this.name
  capacity_providers = ["FARGATE", "FARGATE_SPOT"]

  depends_on = [time_sleep.ecs_service_linked_role]
}

resource "aws_cloudwatch_log_group" "this" {
  name              = "/ecs/${local.regional_name}"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

# One container definition for both task definitions, so a setting cannot reach
# one and miss the other. Only the role and the task definition it names differ: the
# orchestrator launches workers from the worker family, and a worker's
# COLLECTOR_ECS_TASK_DEF_ARN is the ECS workload discoverer's self-skip prefix. The
# orchestrator family's ARN prefixes both families, so the scanner never scans its own tasks.
locals {
  scanner_task_def_arn_env = {
    orchestrator = local.worker_task_definition_family_arn
    worker       = local.task_definition_family_arn
  }

  scanner_environment = {
    for role, task_def_arn in local.scanner_task_def_arn_env : role => concat([
      { name = "COLLECTOR_TENANT_NAME", value = local.tenant_name },
      { name = "COLLECTOR_CUSTOMER_ID", value = local.customer_id },
      { name = "COLLECTOR_REGION", value = local.region },
      { name = "COLLECTOR_STREAM_SCAN_URL", value = local.stream_scan_url },
      { name = "COLLECTOR_STREAM_SCAN_WORKSPACE", value = local.customer_id },
      { name = "COLLECTOR_SCAN_LANGUAGE_PACKAGES", value = tostring(var.scan_language_packages) },
      { name = "COLLECTOR_SCAN_DATABASES", value = tostring(var.scan_databases) },
      { name = "COLLECTOR_SCAN_AI_WORKLOADS", value = tostring(var.scan_ai_workloads) },
      { name = "COLLECTOR_SCAN_SECRETS", value = tostring(var.scan_secrets) },
      { name = "COLLECTOR_SCAN_DATA_VOLUMES", value = tostring(var.scan_data_volumes) },
      { name = "COLLECTOR_SCAN_KUBERNETES_VOLUMES", value = tostring(var.scan_kubernetes_volumes) },
      { name = "COLLECTOR_SCAN_STOPPED_VMS", value = tostring(var.scan_stopped_vms) },
      { name = "COLLECTOR_STOPPED_VM_SCAN_DAY", value = var.stopped_vm_scan_day },
      # The task role may tag its snapshots scanned (MarkScannedSnapshots).
      { name = "COLLECTOR_MARK_SCANNED", value = "true" },
      # Normalized, not raw: the scanner's comma split would otherwise see " ecs".
      { name = "COLLECTOR_WORKLOAD_KINDS", value = join(",", local.workload_kind_list) },
      # Instance shards get false on RunTask; this governs the orchestrator and workload child.
      { name = "COLLECTOR_WORKLOAD_ONLY", value = tostring(var.scan_workload_only) },
      { name = "COLLECTOR_ROLE", value = role },
      { name = "COLLECTOR_SHARD_SIZE", value = tostring(var.shard_size) },
      { name = "COLLECTOR_MAX_CONCURRENT_SHARDS", value = tostring(var.max_concurrent_shards) },
      { name = "COLLECTOR_ECS_CLUSTER_ARN", value = aws_ecs_cluster.this.arn },
      { name = "COLLECTOR_ECS_TASK_DEF_ARN", value = task_def_arn },
      { name = "COLLECTOR_ECS_SUBNET_IDS", value = join(",", local.scanner_subnet_ids) },
      { name = "COLLECTOR_ECS_SECURITY_GROUP_ID", value = aws_security_group.this.id },
      # The scanner uses Spot only when this is set, since older clusters lack FARGATE_SPOT.
      { name = "COLLECTOR_ECS_CAPACITY_PROVIDER", value = "FARGATE_SPOT" },
      { name = "COLLECTOR_ECS_RETRY_CPU", value = local.retry_cpu },
      { name = "COLLECTOR_ECS_RETRY_MEMORY", value = local.retry_memory },
      ], local.scanner_public_ip ? [
      # The orchestrator's children need a public IP too, with no NAT.
      { name = "COLLECTOR_ECS_ASSIGN_PUBLIC_IP", value = "true" },
      ] : [], local.byo_ebs_endpoint ? [
      # The regional name comes first, ahead of the zonal ones.
      { name = "AWS_ENDPOINT_URL_EBS", value = "https://${aws_vpc_endpoint.ebs_byo[0].dns_entry[0].dns_name}" },
    ] : [], local.data_stores_environment)
  }

  scanner_container = {
    name      = "scanner"
    image     = local.scanner_image
    essential = true
    secrets = [
      {
        name      = "COLLECTOR_STREAM_SCAN_TOKEN"
        valueFrom = aws_secretsmanager_secret.collection_token.arn
      },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.this.name
        "awslogs-region"        = local.region
        "awslogs-stream-prefix" = "scanner"
      }
    }
  }
}

# The workers: instance shards and the workload child.
resource "aws_ecs_task_definition" "worker" {
  family                   = local.worker_name
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  ephemeral_storage {
    size_in_gib = var.ephemeral_storage_size_gib
  }

  # A Spot interruption sends SIGTERM two minutes before the stop: time for the failed report.
  container_definitions = jsonencode([merge(local.scanner_container, {
    environment = local.scanner_environment["worker"]
    stopTimeout = 120
  })])

  tags = local.tags

  depends_on = [aws_secretsmanager_secret_version.collection_token]

  lifecycle {
    # Every attribute is ForceNew: register the replacement before deregistering the
    # old revision, so the family always has an ACTIVE one; destroy still deregisters.
    create_before_destroy = true

    precondition {
      condition     = local.task_sizing_is_valid
      error_message = "Fargate rejects task_cpu = ${var.task_cpu} with task_memory = ${var.task_memory}. At that CPU size the allowed memory values are ${join(", ", [for m in local.task_memory_allowed : tostring(m)])} MiB."
    }

    # The configuration checks live on the worker, the first task definition registered:
    # the orchestrator depends on it, so neither is registered with a bad value, even when
    # the values are only known at apply.

    # public.ecr.aws has no aws-cn presence, so fail at plan rather than at task start.
    precondition {
      condition     = local.partition != "aws-cn" || !startswith(local.scanner_image, "public.ecr.aws/")
      error_message = "scanner_image points at public.ecr.aws, which the aws-cn partition cannot reach. Mirror the image into an ECR registry in your China account and set scanner_image to it."
    }

    # Nothing else constrains the scheme: derived_tenant_name strips http:// as well.
    precondition {
      condition     = startswith(local.api_url, "https://")
      error_message = "The Stream host resolved to \"${local.api_url}\", which is not https. The scanner posts SBOMs and its collection token there; set the streamsec provider host to an https URL."
    }

    precondition {
      condition     = local.tenant_name != ""
      error_message = "tenant_name resolved to an empty string, which tags every SBOM with a tenant that does not exist. Leave it unset to derive the tenant from the provider host, or set your tenant name."
    }

    # A precondition, not a validation: cross-variable validation needs Terraform 1.9.
    precondition {
      condition     = !var.scan_workload_only || local.scan_workloads
      error_message = "scan_workload_only = true with an empty workload_kinds would scan nothing at all. Set workload_kinds to \"lambda\", \"ecs\" or \"lambda,ecs\", or set scan_workload_only = false to scan EC2 instance disks."
    }

    precondition {
      condition     = local.customer_id != ""
      error_message = "customer_id is required and must not be blank: set it to the same workspace_id configured on the streamsec provider."
    }
  }
}

# The orchestrator: the schedule and the initial scan start this one. It launches workers
# from the worker family, which must exist first.
resource "aws_ecs_task_definition" "this" {
  family                   = local.name
  cpu                      = local.orchestrator_cpu
  memory                   = local.orchestrator_memory
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  execution_role_arn       = aws_iam_role.execution.arn
  # With scan_data_stores, its own role, so workers can't start a data child.
  task_role_arn = coalesce(one(aws_iam_role.orchestrator[*].arn), aws_iam_role.task.arn)

  container_definitions = jsonencode([merge(local.scanner_container, {
    environment = local.scanner_environment["orchestrator"]
  })])

  tags = local.tags

  # Also what makes the worker's configuration checks guard this one. And on an upgrade,
  # a worker that fails to register leaves the orchestrator, and so the schedule's
  # revision-pinned role, on the old revision.
  depends_on = [
    aws_secretsmanager_secret_version.collection_token,
    aws_ecs_task_definition.worker,
  ]

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_cloudwatch_event_rule" "daily" {
  name                = "${local.regional_name}-daily"
  description         = "Trigger the Stream Security EBS scanner on a schedule"
  schedule_expression = var.schedule_expression
  # Variable, not a literal, so a rule disabled in the console survives the next apply.
  state = var.schedule_enabled ? "ENABLED" : "DISABLED"

  tags = local.tags
}

# Known gap: no DLQ and no retry policy, so a persistently failing RunTask is discarded.
resource "aws_cloudwatch_event_target" "daily" {
  rule      = aws_cloudwatch_event_rule.daily.name
  target_id = "ebs-scanner-daily"
  arn       = aws_ecs_cluster.this.arn
  role_arn  = aws_iam_role.events.arn

  ecs_target {
    task_definition_arn = aws_ecs_task_definition.this.arn
    launch_type         = "FARGATE"
    task_count          = 1

    network_configuration {
      subnets         = local.scanner_subnet_ids
      security_groups = [aws_security_group.this.id]
      # A public IP only in the public-IP layout, which has no NAT.
      assign_public_ip = local.scanner_public_ip
    }
  }

  # The task definition references only role ARNs, so no policy or egress path is implicit.
  # Not the capacity providers: the events role is pinned to the new revision as soon as it
  # exists, so a failed PutClusterCapacityProviders holding this target on the old revision
  # would deny every scheduled scan. The orchestrator runs on FARGATE, and workers fall back
  # from Spot.
  depends_on = [
    aws_route.private_nat,
    aws_route_table_association.private,
    aws_route.public_internet,
    aws_route_table_association.public,
    aws_vpc_security_group_egress_rule.all,
    aws_vpc_security_group_egress_rule.data_https,
    aws_vpc_security_group_egress_rule.data_dns,
    aws_vpc_security_group_egress_rule.data_copies,
    # Private DNS points the EBS API at the endpoint ENI; scanning before its ingress rule fails.
    aws_vpc_endpoint.ebs,
    aws_vpc_endpoint.ebs_byo,
    aws_vpc_endpoint.s3,
    aws_vpc_security_group_ingress_rule.endpoints_https,
    aws_iam_role_policy.events,
    aws_iam_role_policy.task,
    aws_iam_role_policy.orchestrator,
    aws_iam_role_policy.execution_secrets,
    aws_iam_role_policy_attachment.execution,
    # With scan_data_stores: the data policy, the DynamoDB endpoint and the copies' network.
    aws_iam_role_policy.data_stores,
    aws_iam_role_policy.data_plan,
    aws_iam_role_policy.data_task_spokes,
    aws_iam_role_policy.orchestrator_scan,
    aws_iam_role_policy_attachment.data_exclusions,
    aws_vpc_endpoint.dynamodb,
    aws_db_subnet_group.copies,
    aws_vpc_security_group_ingress_rule.copies,
  ]
}

# One immediate scan at apply time; errors are swallowed, the daily schedule is the fallback.
data "archive_file" "initial_scan" {
  count = var.trigger_initial_scan ? 1 : 0

  type        = "zip"
  source_file = "${path.module}/lambda/initial_scan.py"
  # Per instance: path.module is the same directory for every instantiation of a local module.
  output_path = "${path.module}/lambda/initial_scan-${local.regional_name}.zip"
}

resource "aws_cloudwatch_log_group" "initial_scan" {
  count = var.trigger_initial_scan ? 1 : 0

  name              = "/aws/lambda/${local.regional_name}-initial-scan"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_lambda_function" "initial_scan" {
  count = var.trigger_initial_scan ? 1 : 0

  function_name = "${local.regional_name}-initial-scan"
  role          = aws_iam_role.initial_scan[0].arn
  handler       = "initial_scan.handler"
  # Matches the CloudFormation template's runtime.
  runtime = "python3.12"

  # Room for the retry ladder (50s, covering IAM eventual consistency) plus the RunTask calls.
  timeout = 120

  filename         = data.archive_file.initial_scan[0].output_path
  source_code_hash = data.archive_file.initial_scan[0].output_base64sha256

  environment {
    variables = {
      CLUSTER_ARN       = aws_ecs_cluster.this.arn
      TASK_DEF_ARN      = aws_ecs_task_definition.this.arn
      SUBNET_IDS        = join(",", local.scanner_subnet_ids)
      SECURITY_GROUP_ID = aws_security_group.this.id
      ASSIGN_PUBLIC_IP  = local.scanner_public_ip ? "ENABLED" : "DISABLED"
    }
  }

  depends_on = [aws_cloudwatch_log_group.initial_scan]

  tags = local.tags
}

resource "aws_lambda_invocation" "initial_scan" {
  count = var.trigger_initial_scan ? 1 : 0

  function_name = aws_lambda_function.initial_scan[0].function_name
  input         = jsonencode({})

  # Every policy must be attached before the task launches; a failure here is never retried.
  depends_on = [
    aws_route.private_nat,
    aws_route_table_association.private,
    aws_route.public_internet,
    aws_route_table_association.public,
    aws_vpc_security_group_egress_rule.all,
    aws_vpc_security_group_egress_rule.data_https,
    aws_vpc_security_group_egress_rule.data_dns,
    aws_vpc_security_group_egress_rule.data_copies,
    aws_vpc_endpoint.ebs,
    aws_vpc_endpoint.ebs_byo,
    aws_vpc_endpoint.s3,
    aws_vpc_security_group_ingress_rule.endpoints_https,
    aws_iam_role_policy.initial_scan,
    # The first scan's workers start on Spot, so FARGATE_SPOT must be on the cluster.
    aws_ecs_cluster_capacity_providers.this,
    # The function swallows every failure, so CloudWatch is the only place one is visible.
    aws_iam_role_policy_attachment.initial_scan_basic,
    aws_iam_role_policy.task,
    aws_iam_role_policy.orchestrator,
    aws_iam_role_policy.execution_secrets,
    aws_iam_role_policy_attachment.execution,
    aws_cloudwatch_event_target.daily,
  ]

  # Fires once per Lambda, not per apply: re-invocation hangs off function_name (ForceNew).
}

# Tells Stream the scanner is installed in this region and can scan other accounts, and on
# destroy that it is gone. After the whole scanner (the schedule depends on all of it), so it
# is created last and destroyed first.
resource "streamsec_aws_volume_scanner_ack" "this" {
  account_id     = data.streamsec_aws_account.this.id
  region         = local.region
  module_version = local.module_version
  # Null when off, so an install without data stores sends what it did before.
  scan_data_stores = var.scan_data_stores ? true : null
  data_store_types = var.scan_data_stores ? var.data_store_types : null

  depends_on = [
    aws_cloudwatch_event_target.daily,
    aws_ecs_cluster_capacity_providers.this,
  ]
}
