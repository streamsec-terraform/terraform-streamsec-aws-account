# NOTE: `terraform test` on this file needs Terraform >= 1.7 (mock_provider).

mock_provider "aws" {
  # The apply runs need real-looking ARNs: the provider validates them.
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111111111111:role/streamsec-data-export-eu-west-1" }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn    = "arn:aws:kms:eu-west-1:111111111111:key/export"
      key_id = "export"
    }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::streamsec-data-export-111111111111-eu-west-1" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111111111111" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
}

variables {
  name             = "streamsec-data-export"
  region           = "eu-west-1"
  reader_role_arns = ["arn:aws:iam::111111111111:role/scanner"]
}

# The scanner builds these names itself.
run "names_are_the_ones_the_scanner_looks_for" {
  command = plan

  assert {
    condition     = aws_iam_role.this.name == "streamsec-data-export-eu-west-1"
    error_message = "The export role must be <name>-<region>."
  }

  assert {
    condition     = aws_s3_bucket.this.bucket == "streamsec-data-export-111111111111-eu-west-1"
    error_message = "The export bucket must be <name>-<account id>-<region>."
  }

  assert {
    condition     = aws_kms_alias.this.name == "alias/streamsec-data-export"
    error_message = "The export key's alias must be alias/<name>."
  }

  assert {
    condition = alltrue([
      aws_s3_bucket.this.region == "eu-west-1",
      aws_kms_key.this.region == "eu-west-1",
      aws_kms_alias.this.region == "eu-west-1",
      aws_s3_bucket_policy.this.region == "eu-west-1",
    ])
    error_message = "The bucket and the key must be in the given Region, whatever the provider's."
  }
}

run "another_name_gets_its_own_role_bucket_and_alias" {
  command = plan

  variables {
    name = "teamb-streamsec-data-export"
  }

  assert {
    condition = alltrue([
      aws_iam_role.this.name == "teamb-streamsec-data-export-eu-west-1",
      aws_s3_bucket.this.bucket == "teamb-streamsec-data-export-111111111111-eu-west-1",
      aws_kms_alias.this.name == "alias/teamb-streamsec-data-export",
    ])
    error_message = "The role, bucket and alias must all follow name, so two names never share them."
  }
}

run "name_refuses_a_leading_hyphen" {
  command = plan

  variables {
    name = "-streamsec-data-export"
  }

  expect_failures = [var.name]
}

run "name_refuses_uppercase" {
  command = plan

  variables {
    name = "Teamb-streamsec-data-export"
  }

  expect_failures = [var.name]
}

run "name_refuses_more_than_34_characters" {
  command = plan

  variables {
    name = "abcdefghijklm-streamsec-data-export"
  }

  expect_failures = [var.name]
}

run "name_refuses_a_reserved_bucket_prefix" {
  command = plan

  variables {
    name = "xn--streamsec-data-export"
  }

  expect_failures = [var.name]
}

run "bucket_is_private_short_lived_and_on_its_own_key" {
  command = apply

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.this.block_public_acls,
      aws_s3_bucket_public_access_block.this.block_public_policy,
      aws_s3_bucket_public_access_block.this.ignore_public_acls,
      aws_s3_bucket_public_access_block.this.restrict_public_buckets,
    ])
    error_message = "All public access must be blocked."
  }

  assert {
    condition = length(aws_s3_bucket_lifecycle_configuration.this.rule) == 1 && alltrue([for rule in aws_s3_bucket_lifecycle_configuration.this.rule : alltrue([
      rule.status == "Enabled",
      one(rule.expiration).days == 2,
      one(rule.abort_incomplete_multipart_upload).days_after_initiation == 1,
    ])])
    error_message = "Exports must expire after 2 days."
  }

  assert {
    condition = length(aws_s3_bucket_server_side_encryption_configuration.this.rule) == 1 && alltrue([for rule in aws_s3_bucket_server_side_encryption_configuration.this.rule : alltrue([
      one(rule.apply_server_side_encryption_by_default).sse_algorithm == "aws:kms",
      one(rule.apply_server_side_encryption_by_default).kms_master_key_id == aws_kms_key.this.arn,
    ])])
    error_message = "Exports must be encrypted with the set's own key."
  }

  assert {
    condition     = aws_kms_key.this.enable_key_rotation && aws_kms_key.this.deletion_window_in_days == 7
    error_message = "The key rotates and goes 7 days after a destroy."
  }

  assert {
    condition     = aws_s3_bucket.this.force_destroy
    error_message = "A destroy must not stop on exports still in the bucket."
  }
}

run "only_the_readers_and_rds_get_the_exports" {
  command = apply

  assert {
    condition = jsonencode([
      for statement in jsondecode(aws_s3_bucket_policy.this.policy).Statement : statement
      if statement.Sid == "OnlyTheScannerReadsExports"
      ]) == jsonencode([{
        Sid       = "OnlyTheScannerReadsExports"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:GetObject*"
        Resource  = "arn:aws:s3:::streamsec-data-export-111111111111-eu-west-1/*"
        Condition = { ArnNotEquals = { "aws:PrincipalArn" = [
          "arn:aws:iam::111111111111:role/scanner",
          "arn:aws:iam::111111111111:role/streamsec-data-export-eu-west-1",
        ] } }
    }])
    error_message = "Everyone but the readers and the export role must be denied GetObject and GetObjectVersion."
  }

  assert {
    condition = jsonencode(jsondecode(aws_iam_role.this.assume_role_policy).Statement) == jsonencode([{
      Effect    = "Allow"
      Principal = { Service = "export.rds.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = { StringEquals = { "aws:SourceAccount" = "111111111111" } }
    }])
    error_message = "Only RDS exports of this account may assume the export role."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.this.policy).Statement[0].Resource == [
      "arn:aws:s3:::streamsec-data-export-111111111111-eu-west-1",
      "arn:aws:s3:::streamsec-data-export-111111111111-eu-west-1/*",
    ]
    error_message = "The export role may write to its own bucket only."
  }

  assert {
    condition     = jsonencode(jsondecode(aws_iam_role_policy.this.policy).Statement[0].Condition) == jsonencode({ StringEquals = { "s3:ResourceAccount" = "111111111111" } })
    error_message = "The export role may write only to a bucket of this account."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.this.policy).Statement[1].Resource == "arn:aws:kms:eu-west-1:111111111111:key/export"
    error_message = "The export role may use its own key only, for the bucket's default encryption."
  }
}
