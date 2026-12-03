variable "bucket_name" {
  description = "Name of the S3 bucket of logs. It must be in the account of the AWS credentials."
  type        = string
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
      length(f) + (length(regexall("/$", f)) > 0 ? 0 : 1) <= 1024 && length(regexall("[\\x00-\\x1f]", f)) == 0
    ])
    error_message = "A folder, with its trailing /, must have at most 1024 characters, and no control characters."
  }
}

variable "kms_key_arn" {
  description = "KMS key ARN of the bucket files, not an alias. null = found by Stream at plan."
  type        = string
  default     = null
}

variable "kms_grant" {
  description = "Create a KMS grant (Decrypt) for the collector role when the key is in this account."
  type        = bool
  default     = true
}

variable "delivery_mode" {
  description = "How the collector learns of new files: eventbridge (the stack turns on the bucket's EventBridge notifications; with aws_s3_bucket_notification, set eventbridge = true there), sqs, sns or controltower (both need topic_arn)."
  type        = string
  default     = "eventbridge"

  validation {
    condition     = contains(["eventbridge", "sqs", "sns", "controltower"], var.delivery_mode)
    error_message = "delivery_mode must be eventbridge, sqs, sns or controltower."
  }
}

variable "topic_arn" {
  description = "SNS topic ARN for delivery_mode sns or controltower. Must be null for the other modes."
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
  description = "Minutes to wait for the CloudFormation stack, and for the install to finish in Stream."
  type        = number
  default     = 30

  validation {
    condition     = var.stack_timeout_minutes >= 1 && floor(var.stack_timeout_minutes) == var.stack_timeout_minutes
    error_message = "stack_timeout_minutes must be a whole number of at least 1."
  }
}
