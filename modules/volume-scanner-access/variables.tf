variable "hub_account_id" {
  description = "Stream Security id of the hub: the integrated AWS account whose volume scanner scans this one (streamsec_aws_account's id, not the 12-digit AWS account id)."
  type        = string
  nullable    = false

  validation {
    condition     = trimspace(var.hub_account_id) != ""
    error_message = "hub_account_id must not be blank: set it to the Stream Security id of the hub account (the id of its streamsec_aws_account)."
  }
}

variable "tags" {
  description = "A map of additional tags to add to the IAM role"
  type        = map(string)
  default     = {}
  nullable    = false
}

variable "scan_data_stores" {
  description = "Let the hub's scanner sample this account's S3 buckets, DynamoDB tables and RDS databases for sensitive data, read only. Databases are read from exports of their automated snapshots, never restored. Adds a data role, which only the hub's data scanner can assume, and an export bucket, role and KMS key in each of data_export_regions. Stores tagged streamsec:data-scan = off are skipped."
  type        = bool
  default     = false
  nullable    = false
}

variable "data_export_regions" {
  description = "With scan_data_stores: the Regions where the hub may export this account's RDS snapshots, those where it scans this account. Each gets an export bucket, role and KMS key (about $1 a month for the key). Empty means the provider's Region."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for region in var.data_export_regions : can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]+$", region))])
    error_message = "data_export_regions takes Region names, such as eu-west-1."
  }
}
