variable "display_name" {
  description = "Name of the organization in Stream Security. Default: the AWS organization id. A later change is refused."
  type        = string
  default     = null
}

variable "organizational_units" {
  description = "Organizational units to connect. Each entry is an OU name, an OU id (ou-...), or the root (Root or r-...). Give top-level OUs only."
  type        = list(string)

  validation {
    condition     = length(var.organizational_units) > 0
    error_message = "organizational_units must not be empty."
  }
}

variable "realtime_regions" {
  description = "Regions for real-time events. null = what Stream found, which can mean real-time off. [] = real-time off. A non-empty list must contain us-east-1."
  type        = list(string)
  default     = null

  validation {
    condition     = var.realtime_regions == null ? true : (length(var.realtime_regions) == 0 || contains(var.realtime_regions, "us-east-1"))
    error_message = "A non-empty realtime_regions must contain us-east-1."
  }
}

variable "regions_to_skip" {
  description = "Regions Stream does not scan. Must not contain us-east-1."
  type        = list(string)
  default     = []

  validation {
    condition     = !contains(var.regions_to_skip, "us-east-1")
    error_message = "regions_to_skip must not contain us-east-1."
  }
}

variable "management_collector" {
  description = "Also deploy the collectors in the management account. A later change is refused."
  type        = bool
  default     = false
}

variable "auto_onboard" {
  description = "Scan new accounts in the connected OUs automatically. Not with included_account_ids, which is exact."
  type        = bool
  default     = true
}

variable "included_account_ids" {
  description = "Scan only these account ids; accounts that join later are not scanned. Not allowed together with excluded_account_ids or exclude_account_tags."
  type        = list(string)
  default     = []
}

variable "excluded_account_ids" {
  description = "Account ids Stream does not scan."
  type        = list(string)
  default     = []
}

variable "exclude_account_tags" {
  description = "Accounts that have every key/value of this map are not scanned. Read at each plan."
  type        = map(string)
  default     = {}
}

variable "retry_token" {
  description = "Any string. A change updates both stacks (access and install). Set it to a value in the template_updates output to take that update."
  type        = string
  default     = ""
}

variable "tags" {
  description = "Tags for the CloudFormation stacks."
  type        = map(string)
  default     = {}
}

variable "stack_timeout_minutes" {
  description = "Minutes to wait for each CloudFormation stack, and for the install to finish in Stream."
  type        = number
  default     = 60

  validation {
    condition     = var.stack_timeout_minutes >= 1 && floor(var.stack_timeout_minutes) == var.stack_timeout_minutes
    error_message = "stack_timeout_minutes must be a whole number of at least 1."
  }
}
