data "aws_caller_identity" "current" {}

locals {
  # "" once var.wait_for is known; unknown until then, so the Stream lookups below wait for it.
  wait    = var.wait_for == null ? "" : substr(var.wait_for, 0, 0)
  buckets = toset(var.bucket_names)
  # Same as Stream: a folder ends with /.
  folders = [for f in var.folders : length(regexall("/$", f)) > 0 ? f : "${f}/"]
}

data "aws_s3_bucket" "this" {
  for_each = local.buckets
  bucket   = each.key
  region   = var.bucket_region
}

data "streamsec_aws_account" "this" {
  cloud_account_id = "${data.aws_caller_identity.current.account_id}${local.wait}"
  # An organization onboarding adds member accounts a few minutes after its install.
  wait_minutes = var.wait_for == null ? 0 : var.stack_timeout_minutes
}

resource "streamsec_aws_log_source" "this" {
  for_each = local.buckets

  kind        = "bucket"
  account_id  = data.streamsec_aws_account.this.id
  bucket      = each.key
  region      = data.aws_s3_bucket.this[each.key].bucket_region
  read        = var.read
  folders     = local.folders
  kms_key_arn = var.kms_key_arn
  # With wait_for the account can be unknown at the first plan; a key found at apply would break the plan.
  find_kms_key    = var.wait_for == null
  delivery_mode   = var.delivery_mode
  topic_arn       = var.topic_arn
  eks_audit_files = var.eks_audit_files
  retry_token     = var.retry_token

  lifecycle {
    precondition {
      # Without a key the KMS grant would have no key_id (for example a bucket with SSE-S3).
      condition     = var.kms_key_account_id == null || var.kms_key_arn != null
      error_message = "kms_key_account_id needs kms_key_arn."
    }
  }
}

locals {
  # Stack parameters except the NoEcho CollectionToken.
  stack_inputs = { for b in local.buckets : b => merge(
    { for k, v in streamsec_aws_log_source.this[b].parameters : k => v if k != "CollectionToken" },
    { Read = var.read, Folders = join(",", local.folders) },
  ) }
}

resource "aws_cloudformation_stack" "this" {
  for_each = local.buckets

  name         = streamsec_aws_log_source.this[each.key].stack_name
  region       = data.aws_s3_bucket.this[each.key].bucket_region # the stack region; known at plan
  template_url = streamsec_aws_log_source.this[each.key].template_url
  capabilities = ["CAPABILITY_NAMED_IAM", "CAPABILITY_IAM"]

  # The real token always: AWS reads the hidden (NoEcho) token back as ****, so each plan shows an
  # update that changes nothing. Sending **** instead would replace the token (no UsePreviousValue).
  parameters = merge(local.stack_inputs[each.key], {
    CollectionToken = streamsec_aws_log_source.this[each.key].parameters["CollectionToken"]
  })

  timeouts {
    create = "${var.stack_timeout_minutes}m"
    update = "${var.stack_timeout_minutes}m"
    delete = "${var.stack_timeout_minutes}m"
  }
}

data "aws_lambda_function" "collector" {
  for_each      = local.buckets
  function_name = aws_cloudformation_stack.this[each.key].outputs["Collector"]
  region        = data.aws_s3_bucket.this[each.key].bucket_region
}

locals {
  kms_keys = { for b in local.buckets : b => streamsec_aws_log_source.this[b].kms_key_arn }
  # Buckets whose key is in this account: Terraform can grant the collector access. With kms_key_account_id
  # the decision does not read the ARN, which can be known only at apply (a key made in the same apply).
  kms_grants = toset([
    for b, key in local.kms_keys : b
    if var.kms_grant && (var.kms_key_account_id != null ? var.kms_key_account_id == data.aws_caller_identity.current.account_id :
    key != null && try(split(":", key)[4], "") == data.aws_caller_identity.current.account_id)
  ])
}

resource "aws_kms_grant" "collector" {
  for_each = local.kms_grants

  name              = "streamsec-${streamsec_aws_log_source.this[each.key].id}"
  key_id            = local.kms_keys[each.key]
  grantee_principal = data.aws_lambda_function.collector[each.key].role
  operations        = ["Decrypt"]
  region            = data.aws_s3_bucket.this[each.key].bucket_region # an S3 key is in the bucket region; known at plan

  # The no-op stack update makes the collector role unknown at plan. The role can change only with a new
  # stack or a new template (retry_token), so the grant is made again then.
  lifecycle {
    ignore_changes       = [grantee_principal]
    replace_triggered_by = [aws_cloudformation_stack.this[each.key].id, streamsec_aws_log_source.this[each.key].template_url]
  }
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
