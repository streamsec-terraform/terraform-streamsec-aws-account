data "aws_caller_identity" "current" {}

locals {
  org = length(var.organizational_units) > 0
  # "" once var.wait_for is known; unknown until then, so the Stream lookups below wait for it.
  wait = var.wait_for == null ? "" : substr(var.wait_for, 0, 0)
}

# Account mode: the caller may be a member account without Organizations permissions.
data "aws_organizations_organization" "this" {
  count = local.org ? 1 : 0
}

locals {
  organization = local.org ? data.aws_organizations_organization.this[0] : null
  root_id      = try(local.organization.roots[0].id, "") # empty for a member account
  is_mgmt      = local.org ? data.aws_caller_identity.current.account_id == local.organization.master_account_id : true
}

data "aws_organizations_organizational_unit_descendant_organizational_units" "all" {
  count     = local.org ? 1 : 0
  parent_id = local.root_id

  lifecycle {
    precondition {
      condition     = local.is_mgmt
      error_message = "Run this module with credentials of the management account."
    }
  }
}

locals {
  # An entry is an id (r-... / ou-...), "Root", or an OU name.
  ou_is_id = {
    for e in distinct(var.organizational_units) :
    e => can(regex("^r-[0-9a-z]{4,32}$", e)) || can(regex("^ou-[0-9a-z]{4,32}-[a-z0-9]{8,32}$", e))
  }

  ou_children = local.org ? data.aws_organizations_organizational_unit_descendant_organizational_units.all[0].children : []

  ou_name_matches = {
    for e in distinct(var.organizational_units) :
    e => [for c in local.ou_children : c.id if c.name == e]
    if !local.ou_is_id[e] && e != "Root"
  }

  ou_name_problems = [
    for e, ids in local.ou_name_matches :
    length(ids) == 0 ? "OU \"${e}\" not found" : "OU name \"${e}\" matches several OUs: ${join(", ", ids)}"
    if length(ids) != 1
  ]

  # Sorted, so a reorder does not replace an organization source.
  organizational_unit_ids = sort(distinct([
    for e in var.organizational_units :
    e == "Root" ? local.root_id : (local.ou_is_id[e] ? e : try(local.ou_name_matches[e][0], e))
  ]))
  regions = sort(distinct(var.regions))

  trusted_access = local.org ? contains(local.organization.aws_service_access_principals, "member.org.stacksets.cloudformation.amazonaws.com") : true
}

data "streamsec_aws_account" "this" {
  count            = local.org ? 0 : 1
  cloud_account_id = "${data.aws_caller_identity.current.account_id}${local.wait}"
}

resource "streamsec_aws_log_source" "this" {
  kind            = local.org ? "eks_org" : "eks_account"
  account_id      = local.org ? null : data.streamsec_aws_account.this[0].id
  organization_id = var.organization_id == null ? null : "${var.organization_id}${local.wait}"
  ou_ids          = local.org ? local.organizational_unit_ids : null
  regions         = local.regions
  retry_token     = var.retry_token

  lifecycle {
    precondition {
      condition     = local.is_mgmt
      error_message = "Run this module with credentials of the management account."
    }
    precondition {
      condition     = local.trusted_access
      error_message = "Turn on trusted access for CloudFormation StackSets in AWS Organizations."
    }
    precondition {
      condition     = length(local.ou_name_problems) == 0
      error_message = join("; ", local.ou_name_problems)
    }
    precondition {
      condition     = local.org || var.organization_id == null
      error_message = "organization_id needs organizational_units."
    }
  }
}

locals {
  # Stack parameters except the NoEcho CollectionToken.
  stack_inputs = merge(
    { for k, v in streamsec_aws_log_source.this.parameters : k => v if k != "CollectionToken" },
    local.org ? {} : { Regions = join(",", local.regions) },
    var.retry_token == null ? {} : { RetryToken = var.retry_token },
  )
}

# The token as the stack needs it: real on create or change, **** otherwise (see the resource docs).
resource "streamsec_aws_stack_token" "this" {
  value = streamsec_aws_log_source.this.parameters["CollectionToken"]
  triggers = merge(local.stack_inputs, {
    name         = streamsec_aws_log_source.this.stack_name
    region       = streamsec_aws_log_source.this.stack_region
    template_url = streamsec_aws_log_source.this.template_url
  })
}

resource "aws_cloudformation_stack" "this" {
  name         = streamsec_aws_log_source.this.stack_name
  region       = streamsec_aws_log_source.this.stack_region
  template_url = streamsec_aws_log_source.this.template_url
  capabilities = ["CAPABILITY_NAMED_IAM", "CAPABILITY_IAM"]

  parameters = merge(local.stack_inputs, { CollectionToken = streamsec_aws_stack_token.this.parameter })

  timeouts {
    create = "${var.stack_timeout_minutes}m"
    update = "${var.stack_timeout_minutes}m"
    delete = "${var.stack_timeout_minutes}m"
  }
}

resource "streamsec_aws_log_source_install_ack" "this" {
  log_source_id   = streamsec_aws_log_source.this.id
  timeout_minutes = var.stack_timeout_minutes

  triggers = {
    stack_id     = aws_cloudformation_stack.this.id
    template_url = streamsec_aws_log_source.this.template_url
    regions      = join(",", local.regions)
  }
}
