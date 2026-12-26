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
  description = "Lets the scanner read every EBS snapshot in this account, not only the ones it creates, so it can scan the disks of your AMIs. That includes your backup snapshots (AWS Backup, Data Lifecycle Manager and manual ones). The scanner never changes or deletes a snapshot it didn't create. False keeps it to its own snapshots, and AMIs aren't scanned."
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
