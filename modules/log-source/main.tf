data "aws_caller_identity" "current" {}

data "aws_s3_bucket" "this" {
  bucket = var.bucket_name
}

data "streamsec_aws_account" "this" {
  cloud_account_id = data.aws_caller_identity.current.account_id
}

locals {
  # Same as Stream: a folder ends with /.
  folders = [for f in var.folders : length(regexall("/$", f)) > 0 ? f : "${f}/"]
}

resource "streamsec_aws_log_source" "this" {
  kind            = "bucket"
  account_id      = data.streamsec_aws_account.this.id
  bucket          = var.bucket_name
  region          = data.aws_s3_bucket.this.bucket_region
  read            = var.read
  folders         = local.folders
  kms_key_arn     = var.kms_key_arn
  delivery_mode   = var.delivery_mode
  topic_arn       = var.topic_arn
  eks_audit_files = var.eks_audit_files
  retry_token     = var.retry_token
}

resource "aws_cloudformation_stack" "this" {
  name         = streamsec_aws_log_source.this.stack_name
  region       = streamsec_aws_log_source.this.stack_region
  template_url = streamsec_aws_log_source.this.template_url
  capabilities = ["CAPABILITY_NAMED_IAM", "CAPABILITY_IAM"]

  parameters = merge(streamsec_aws_log_source.this.parameters, {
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
  function_name = aws_cloudformation_stack.this.outputs["Collector"]
  region        = streamsec_aws_log_source.this.stack_region
}

locals {
  kms_key_arn        = streamsec_aws_log_source.this.kms_key_arn
  kms_key_parts      = local.kms_key_arn == null ? [] : split(":", local.kms_key_arn)
  kms_key_in_account = try(local.kms_key_parts[4], "") == data.aws_caller_identity.current.account_id
}

resource "aws_kms_grant" "collector" {
  count = var.kms_grant && local.kms_key_arn != null && local.kms_key_in_account ? 1 : 0

  name              = "streamsec-${streamsec_aws_log_source.this.id}"
  key_id            = local.kms_key_arn
  grantee_principal = data.aws_lambda_function.collector.role
  operations        = ["Decrypt"]
  region            = local.kms_key_parts[3]
}

resource "streamsec_aws_log_source_install_ack" "this" {
  log_source_id   = streamsec_aws_log_source.this.id
  timeout_minutes = var.stack_timeout_minutes

  triggers = {
    stack_id     = aws_cloudformation_stack.this.id
    template_url = streamsec_aws_log_source.this.template_url
    read         = var.read
    folders      = join(",", local.folders)
  }

  depends_on = [aws_kms_grant.collector]
}
