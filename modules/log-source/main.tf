data "aws_caller_identity" "current" {}

locals {
  buckets = toset(var.bucket_names)
  # Same as Stream: a folder ends with /.
  folders = [for f in var.folders : length(regexall("/$", f)) > 0 ? f : "${f}/"]
}

data "aws_s3_bucket" "this" {
  for_each = local.buckets
  bucket   = each.key
}

data "streamsec_aws_account" "this" {
  cloud_account_id = data.aws_caller_identity.current.account_id
}

resource "streamsec_aws_log_source" "this" {
  for_each = local.buckets

  kind            = "bucket"
  account_id      = data.streamsec_aws_account.this.id
  bucket          = each.key
  region          = data.aws_s3_bucket.this[each.key].bucket_region
  read            = var.read
  folders         = local.folders
  kms_key_arn     = var.kms_key_arn
  delivery_mode   = var.delivery_mode
  topic_arn       = var.topic_arn
  eks_audit_files = var.eks_audit_files
  retry_token     = var.retry_token
}

resource "aws_cloudformation_stack" "this" {
  for_each = local.buckets

  name         = streamsec_aws_log_source.this[each.key].stack_name
  region       = streamsec_aws_log_source.this[each.key].stack_region
  template_url = streamsec_aws_log_source.this[each.key].template_url
  capabilities = ["CAPABILITY_NAMED_IAM", "CAPABILITY_IAM"]

  parameters = merge(streamsec_aws_log_source.this[each.key].parameters, {
    Read    = var.read
    Folders = join(",", local.folders)
  })

  timeouts {
    create = "${var.stack_timeout_minutes}m"
    update = "${var.stack_timeout_minutes}m"
    delete = "${var.stack_timeout_minutes}m"
  }

  # AWS returns the hidden (NoEcho) token as ****, which would show as a change in every plan.
  lifecycle {
    ignore_changes = [parameters["CollectionToken"]]
  }
}

data "aws_lambda_function" "collector" {
  for_each      = local.buckets
  function_name = aws_cloudformation_stack.this[each.key].outputs["Collector"]
  region        = streamsec_aws_log_source.this[each.key].stack_region
}

locals {
  kms_keys = { for b in local.buckets : b => streamsec_aws_log_source.this[b].kms_key_arn }
  # Buckets whose key is in this account: Terraform can grant the collector access.
  kms_grants = {
    for b, key in local.kms_keys : b => split(":", key)
    if var.kms_grant && key != null && try(split(":", key)[4], "") == data.aws_caller_identity.current.account_id
  }
}

resource "aws_kms_grant" "collector" {
  for_each = local.kms_grants

  name              = "streamsec-${streamsec_aws_log_source.this[each.key].id}"
  key_id            = local.kms_keys[each.key]
  grantee_principal = data.aws_lambda_function.collector[each.key].role
  operations        = ["Decrypt"]
  region            = each.value[3]
}

resource "streamsec_aws_log_source_install_ack" "this" {
  for_each = local.buckets

  log_source_id   = streamsec_aws_log_source.this[each.key].id
  timeout_minutes = var.stack_timeout_minutes

  triggers = {
    stack_id     = aws_cloudformation_stack.this[each.key].id
    template_url = streamsec_aws_log_source.this[each.key].template_url
    read         = var.read
    folders      = join(",", local.folders)
  }

  depends_on = [aws_kms_grant.collector]
}
