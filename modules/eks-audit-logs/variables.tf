variable "regions" {
  description = "Regions of the EKS clusters. A change replaces an organization source."
  type        = list(string)
  nullable    = false

  validation {
    condition     = length(var.regions) > 0
    error_message = "regions must not be empty."
  }
}

variable "organizational_units" {
  description = "OU names, OU ids or Root. Empty = only the account of the AWS credentials."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "organization_id" {
  description = "Stream id of the connected organization (module.<organization>.organization_id). Only with organizational_units."
  type        = string
  default     = null
}

variable "retry_token" {
  description = "Change it to deploy the newest template and re-run failed StackSet instances."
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
  description = "A value known only after the account or organization is connected to Stream, and the same after that (for example module.<organization>.install_stack_id). Use it instead of depends_on, which would replace the source on any change of that module."
  type        = string
  default     = null
}
