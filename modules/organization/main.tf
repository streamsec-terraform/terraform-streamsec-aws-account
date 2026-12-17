data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

data "aws_organizations_organization" "this" {}

locals {
  root_id = try(data.aws_organizations_organization.this.roots[0].id, "") # empty for a member account
}

data "aws_organizations_organizational_unit_descendant_organizational_units" "all" {
  parent_id = local.root_id

  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.current.account_id == data.aws_organizations_organization.this.master_account_id
      error_message = "Run this module with credentials of the management account."
    }
  }
}

locals {
  org_id = data.aws_organizations_organization.this.id

  # An entry is an id (r-... / ou-...), "Root", or an OU name.
  ou_is_id = {
    for e in distinct(var.organizational_units) :
    e => can(regex("^r-[0-9a-z]{4,32}$", e)) || can(regex("^ou-[0-9a-z]{4,32}-[a-z0-9]{8,32}$", e))
  }

  ou_name_matches = {
    for e in distinct(var.organizational_units) :
    e => [for c in data.aws_organizations_organizational_unit_descendant_organizational_units.all.children : c.id if c.name == e]
    if !local.ou_is_id[e] && e != "Root"
  }

  ou_name_problems = [
    for e, ids in local.ou_name_matches :
    length(ids) == 0 ? "OU \"${e}\" not found" : "OU name \"${e}\" matches several OUs: ${join(", ", ids)}"
    if length(ids) != 1
  ]

  organizational_unit_ids = distinct([
    for e in var.organizational_units :
    e == "Root" ? local.root_id : (local.ou_is_id[e] ? e : try(local.ou_name_matches[e][0], e))
  ])

  tag_exclusion_enabled = length(var.exclude_account_tags) > 0
  tagged_account_ids = [
    for id, r in data.aws_organizations_resource_tags.account :
    id if alltrue([for k, v in var.exclude_account_tags : try(r.tags[k], null) == v])
  ]
  excluded_account_ids = distinct(concat(var.excluded_account_ids, local.tagged_account_ids))
}

data "aws_organizations_resource_tags" "account" {
  for_each    = local.tag_exclusion_enabled ? toset([for a in data.aws_organizations_organization.this.accounts : a.id]) : toset([])
  resource_id = each.value
}

resource "streamsec_aws_organization" "this" {
  display_name          = coalesce(var.display_name, local.org_id)
  management_account_id = data.aws_caller_identity.current.account_id
  stack_region          = data.aws_region.current.region
  management_collector  = var.management_collector
  regions_to_skip       = toset(var.regions_to_skip)

  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.current.account_id == data.aws_organizations_organization.this.master_account_id
      error_message = "Run this module with credentials of the management account."
    }
    precondition {
      condition     = contains(data.aws_organizations_organization.this.aws_service_access_principals, "member.org.stacksets.cloudformation.amazonaws.com")
      error_message = "Turn on trusted access for CloudFormation StackSets in AWS Organizations."
    }
    precondition {
      condition     = length(local.ou_name_problems) == 0
      error_message = join("; ", local.ou_name_problems)
    }
    precondition {
      condition     = length(var.included_account_ids) == 0 || (length(var.excluded_account_ids) == 0 && length(var.exclude_account_tags) == 0)
      error_message = "included_account_ids cannot be set together with excluded_account_ids or exclude_account_tags."
    }
  }
}

locals {
  access_stack_name = "StreamSecurity-${streamsec_aws_organization.this.suffix}"
  access_template   = "https://${streamsec_aws_organization.this.cft_bucket_name}.s3.amazonaws.com/aws-org-access-latest.yaml"
  # Access stack parameters except the NoEcho CollectionToken.
  access_inputs = {
    ExternalId           = streamsec_aws_organization.this.external_id
    StreamAccountId      = streamsec_aws_organization.this.stream_account_id
    Suffix               = streamsec_aws_organization.this.suffix
    ManagementCollector  = var.management_collector ? "true" : "false"
    StreamApiUrl         = streamsec_aws_organization.this.stream_api_url
    ArtifactBucketPrefix = streamsec_aws_organization.this.artifact_bucket_prefix
    CFTBucketName        = streamsec_aws_organization.this.cft_bucket_name
    RetryToken           = var.retry_token
  }
}

resource "aws_cloudformation_stack" "access" {
  name         = local.access_stack_name
  template_url = local.access_template
  capabilities = ["CAPABILITY_NAMED_IAM", "CAPABILITY_IAM"]
  tags         = var.tags

  # The real token always: AWS reads the hidden (NoEcho) token back as ****, so each plan shows an update that changes nothing.
  parameters = merge(local.access_inputs, { CollectionToken = streamsec_aws_organization.this.collection_token })

  timeouts {
    create = "${var.stack_timeout_minutes}m"
    update = "${var.stack_timeout_minutes}m"
    delete = "${var.stack_timeout_minutes}m"
  }
}

resource "streamsec_aws_organization_connect" "this" {
  organization_id         = streamsec_aws_organization.this.id
  organizational_unit_ids = local.organizational_unit_ids
  realtime_regions        = var.realtime_regions
  auto_onboard            = length(var.included_account_ids) > 0 ? false : var.auto_onboard # the list is exact
  included_account_ids    = var.included_account_ids
  excluded_account_ids    = local.excluded_account_ids

  depends_on = [aws_cloudformation_stack.access]
}

locals {
  folders                    = join(",", streamsec_aws_organization_connect.this.effective_organizational_unit_ids)
  collector_skip_account_ids = join(",", streamsec_aws_organization_connect.this.collector_skip_account_ids)
  realtime_regions           = join(",", streamsec_aws_organization_connect.this.effective_realtime_regions)
}

locals {
  install_stack_name = "StreamSecurity-${streamsec_aws_organization.this.suffix}-Install"
  install_template   = "https://${streamsec_aws_organization.this.cft_bucket_name}.s3.amazonaws.com/aws-org-install-latest.yaml"
  # Install stack parameters except the NoEcho CollectionToken.
  install_inputs = {
    ExternalId              = streamsec_aws_organization.this.external_id
    StreamAccountId         = streamsec_aws_organization.this.stream_account_id
    Suffix                  = streamsec_aws_organization.this.suffix
    StreamApiUrl            = streamsec_aws_organization.this.stream_api_url
    ArtifactBucketPrefix    = streamsec_aws_organization.this.artifact_bucket_prefix
    CFTBucketName           = streamsec_aws_organization.this.cft_bucket_name
    RetryToken              = var.retry_token
    Folders                 = local.folders
    CollectorSkipAccountIds = local.collector_skip_account_ids
    RealtimeRegions         = local.realtime_regions
  }
}

resource "aws_cloudformation_stack" "install" {
  name         = local.install_stack_name
  template_url = local.install_template
  capabilities = ["CAPABILITY_NAMED_IAM", "CAPABILITY_IAM"]
  tags         = var.tags

  parameters = merge(local.install_inputs, { CollectionToken = streamsec_aws_organization.this.collection_token })

  timeouts {
    create = "${var.stack_timeout_minutes}m"
    update = "${var.stack_timeout_minutes}m"
    delete = "${var.stack_timeout_minutes}m"
  }
}

resource "streamsec_aws_organization_install_ack" "this" {
  organization_id  = streamsec_aws_organization.this.id
  install_stack_id = aws_cloudformation_stack.install.id
  # Stack inputs and the account selection: a change of either makes Stream sync and the counts refresh.
  install_parameters_hash = sha256(jsonencode([local.folders, local.collector_skip_account_ids, local.realtime_regions, var.retry_token,
  var.included_account_ids, local.excluded_account_ids, var.auto_onboard]))
  timeout_minutes = var.stack_timeout_minutes
  # Sent again after the pending change: Stream selects every account an added OU brings.
  auto_onboard         = streamsec_aws_organization_connect.this.auto_onboard
  included_account_ids = streamsec_aws_organization_connect.this.included_account_ids
  excluded_account_ids = streamsec_aws_organization_connect.this.excluded_account_ids
}
