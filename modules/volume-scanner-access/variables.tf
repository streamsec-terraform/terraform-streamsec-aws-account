variable "hub_account_id" {
  description = "Stream Security id of the hub: the integrated AWS account whose volume scanner scans this one (streamsec_aws_account's id, not the 12-digit AWS account id)."
  type        = string
  nullable    = false

  validation {
    condition     = trimspace(var.hub_account_id) != ""
    error_message = "hub_account_id must not be blank: set it to the Stream Security id of the hub account (the id of its streamsec_aws_account)."
  }
}

variable "scan_images_at_rest" {
  description = "Lets the scanner read any EBS snapshot this account can access, not only the ones it creates, so it can scan the disks of your AMIs. That includes your backup snapshots (AWS Backup, Data Lifecycle Manager and manual ones). It changes or deletes only snapshots carrying its own tag, Purpose=ebs-package-collector. False keeps it to those, and AMIs aren't scanned."
  type        = bool
  default     = true
  nullable    = false
}

variable "tags" {
  description = "A map of additional tags to add to the IAM role"
  type        = map(string)
  default     = {}
  nullable    = false
}

variable "scan_data_stores" {
  description = "Let the hub's scanner sample this account's S3 buckets, DynamoDB tables and RDS databases for sensitive data, read only. Databases are read from exports of their automated snapshots, never restored. Adds a data role, which only the hub's data scanner can assume, and, with rds in data_store_types, an export bucket, role and KMS key in each of data_export_regions. Stores tagged stream-data-scan = off are skipped."
  type        = bool
  default     = false
  nullable    = false
}

variable "data_store_types" {
  description = "With scan_data_stores: the store types the hub may read in this account, of s3, dynamodb and rds. Only their permissions are granted; export sets are created only with rds. Keep them the same as the hub's: the hub's data_store_types decides what is scanned, and a type left out here shows as unreadable."
  type        = set(string)
  default     = ["s3", "dynamodb", "rds"]
  nullable    = false

  validation {
    condition     = length(var.data_store_types) > 0 && alltrue([for t in var.data_store_types : contains(["s3", "dynamodb", "rds"], t)])
    error_message = "data_store_types takes one or more of s3, dynamodb and rds."
  }
}

variable "data_export_regions" {
  description = "With scan_data_stores and rds in data_store_types: the Regions where the hub may export this account's RDS snapshots, those where it scans this account. Each gets an export bucket, role and KMS key (about $1 a month for the key). Empty means the provider's Region."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for region in var.data_export_regions : can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]+$", region))])
    error_message = "data_export_regions takes Region names, such as eu-west-1."
  }
}
