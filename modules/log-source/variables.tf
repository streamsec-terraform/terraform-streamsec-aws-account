variable "bucket_names" {
  description = "S3 buckets of logs, in the account of the AWS credentials. Each bucket becomes one log source with the settings below."
  type        = list(string)

  validation {
    condition     = length(var.bucket_names) > 0 && length(distinct(var.bucket_names)) == length(var.bucket_names)
    error_message = "bucket_names must have at least one bucket and no duplicates."
  }

  validation {
    condition     = alltrue([for b in var.bucket_names : can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", b))])
    error_message = "Each bucket name must be a plain S3 bucket name (not an ARN or s3:// URL)."
  }
}

variable "read" {
  description = "all = every file, only = only the folders, skip = every file except the folders."
  type        = string
  default     = "all"

  validation {
    condition     = contains(["all", "only", "skip"], var.read)
    error_message = "read must be all, only or skip."
  }
}

variable "folders" {
  description = "Folders for read = only (up to 10) or skip (up to 100). A missing trailing / is added."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition = alltrue([
      for f in var.folders :
      can(regex("^[^/,\"\\\\][^,\"\\\\]*$", f)) && substr(f, 0, 1) != " " && length(regexall("[*?]|\\$\\{", f)) == 0
    ])
    error_message = "A folder must not be empty or start with / or a space, and must not contain , \" \\ * ? or $${."
  }

  validation {
    condition = alltrue([
      for f in var.folders :
      # S3 keys have at most 1024 bytes (UTF-8): bytes from the base64 length, as below.
      length(base64encode(f)) / 4 * 3 - length(regexall("=", base64encode(f))) + (length(regexall("/$", f)) > 0 ? 0 : 1) <= 1024
      && length(regexall("[\\x00-\\x1f]", f)) == 0
    ])
    error_message = "A folder, with its trailing /, must have at most 1024 bytes, and no control characters."
  }

  validation {
    # The stack parameter Folders (folders with their trailing /, joined by commas) has a 4096-byte limit.
    # Bytes from the base64 length: 3 per 4 characters, less the padding.
    condition = (
      length(base64encode(join(",", [for f in var.folders : length(regexall("/$", f)) > 0 ? f : "${f}/"]))) / 4 * 3
      -length(regexall("=", base64encode(join(",", [for f in var.folders : length(regexall("/$", f)) > 0 ? f : "${f}/"]))))
    ) <= 4096
    error_message = "All folders together, with their trailing / and a comma between them, must have at most 4096 bytes."
  }
}

variable "kms_key_arn" {
  description = "KMS key ARN of the files, for every bucket in bucket_names. null = Stream finds each bucket's key at plan."
  type        = string
  default     = null
}

variable "kms_grant" {
  description = "Create a KMS grant for the collector role (key in this account only)."
  type        = bool
  default     = true
}

variable "delivery_mode" {
  description = "How new files reach the collector: eventbridge, sqs, sns or controltower."
  type        = string
  default     = "eventbridge"

  validation {
    condition     = contains(["eventbridge", "sqs", "sns", "controltower"], var.delivery_mode)
    error_message = "delivery_mode must be eventbridge, sqs, sns or controltower."
  }
}

variable "topic_arn" {
  description = "SNS topic ARN, for sns and controltower only."
  type        = string
  default     = null
}

variable "eks_audit_files" {
  description = "The bucket holds EKS audit logs from Firehose."
  type        = bool
  default     = false
}

variable "retry_token" {
  description = "Change it to deploy the newest stack template."
  type        = string
  default     = null
}

variable "stack_timeout_minutes" {
  description = "Minutes to wait for the stack and for Stream to read it."
  type        = number
  default     = 30

  validation {
    condition     = var.stack_timeout_minutes >= 1 && floor(var.stack_timeout_minutes) == var.stack_timeout_minutes
    error_message = "stack_timeout_minutes must be a whole number of at least 1."
  }
}

variable "wait_for" {
  description = "A value known only after the account or organization is connected to Stream, and the same after that (for example module.<organization>.ready_id). Use it instead of depends_on, which would replace the source on any change of that module."
  type        = string
  default     = null
}

variable "bucket_region" {
  description = "Region of the buckets when it is not the AWS provider's region. All buckets in bucket_names must be in it."
  type        = string
  default     = null
}

variable "kms_key_account_id" {
  description = "Account of kms_key_arn, when the ARN is known only at apply (for example a key made in the same apply). The KMS grant is then decided from it, not from the ARN. Only with kms_key_arn."
  type        = string
  default     = null
}
