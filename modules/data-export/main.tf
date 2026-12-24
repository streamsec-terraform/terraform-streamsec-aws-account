data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  tags       = merge(var.tags, { "streamsec:component" = "data-export" })
}

# RDS exports write as this role, into this bucket only; SourceAccount keeps other
# accounts' exports from using it.
resource "aws_iam_role" "this" {
  name = "${var.name}-${var.region}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "export.rds.amazonaws.com" }
        Action    = "sts:AssumeRole"
        Condition = {
          StringEquals = { "aws:SourceAccount" = local.account_id }
        }
      },
    ]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "this" {
  name = "WriteExports"
  role = aws_iam_role.this.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:PutObject*",
          "s3:GetObject*",
          "s3:ListBucket",
          "s3:DeleteObject*",
          "s3:GetBucketLocation",
        ]
        Resource = [
          aws_s3_bucket.this.arn,
          "${aws_s3_bucket.this.arn}/*",
        ]
        Condition = {
          StringEquals = { "s3:ResourceAccount" = local.account_id }
        }
      },
      # The bucket's default encryption uses this key for the export's writes.
      {
        Effect   = "Allow"
        Action   = ["kms:GenerateDataKey*", "kms:Encrypt", "kms:Decrypt", "kms:DescribeKey"]
        Resource = aws_kms_key.this.arn
      },
    ]
  })
}

# Exports need a customer-managed key; the account's IAM decides, as in AWS's default key policy.
resource "aws_kms_key" "this" {
  region = var.region

  description             = "Encrypts Stream Security's database snapshot exports in this Region"
  enable_key_rotation     = true
  deletion_window_in_days = 7

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AccountIamDecides"
        Effect    = "Allow"
        Principal = { AWS = "arn:${local.partition}:iam::${local.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
    ]
  })

  tags = local.tags
}

resource "aws_kms_alias" "this" {
  region = var.region

  name          = "alias/${var.name}"
  target_key_id = aws_kms_key.this.key_id
}

# A fixed name the scanner can find; a name taken elsewhere fails the apply instead
# of exporting there. force_destroy, so a destroy never stops on leftover exports.
resource "aws_s3_bucket" "this" {
  region = var.region

  bucket        = "${var.name}-${local.account_id}-${var.region}"
  force_destroy = true

  tags = local.tags
}

resource "aws_s3_bucket_public_access_block" "this" {
  region = var.region

  bucket                  = aws_s3_bucket.this.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  region = var.region

  bucket = aws_s3_bucket.this.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  region = var.region

  bucket = aws_s3_bucket.this.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.this.arn
    }
    bucket_key_enabled = true
  }
}

# The backstop to the scanner's own delete.
resource "aws_s3_bucket_lifecycle_configuration" "this" {
  region = var.region

  bucket = aws_s3_bucket.this.id
  rule {
    id     = "ExpireExports"
    status = "Enabled"
    filter {}
    expiration {
      days = 2
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

resource "aws_s3_bucket_policy" "this" {
  region = var.region

  bucket = aws_s3_bucket.this.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "TlsOnly"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          aws_s3_bucket.this.arn,
          "${aws_s3_bucket.this.arn}/*",
        ]
        Condition = {
          Bool = { "aws:SecureTransport" = "false" }
        }
      },
      {
        Sid       = "OnlyTheScannerReadsExports"
        Effect    = "Deny"
        Principal = "*"
        # GetObjectVersion reads an unversioned object too.
        Action   = "s3:GetObject*"
        Resource = "${aws_s3_bucket.this.arn}/*"
        Condition = {
          ArnNotEquals = { "aws:PrincipalArn" = concat(var.reader_role_arns, [aws_iam_role.this.arn]) }
        }
      },
    ]
  })

  # Applied together, S3 can abort one of them as a conflicting operation.
  depends_on = [aws_s3_bucket_public_access_block.this]
}
