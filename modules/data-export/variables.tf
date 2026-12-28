variable "name" {
  description = "Name of the export set: the role is <name>-<region>, the bucket <name>-<account id>-<region>, the key alias alias/<name>. The scanner finds them by these names."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,33}$", var.name)) && !startswith(var.name, "xn--") && !startswith(var.name, "sthree-")
    error_message = "name must be 1-34 lowercase letters, digits and hyphens, start with a letter or digit, and not with xn-- or sthree-: it begins the bucket name (in volume-scanner, <resource_prefix>-streamsec-data-export)."
  }
}

variable "region" {
  description = "Region of the bucket and the key."
  type        = string
  nullable    = false
}

variable "reader_role_arns" {
  description = "Roles that may read the exports, besides the export role itself."
  type        = list(string)
  nullable    = false
}

variable "tags" {
  description = "A map of additional tags to add to the created resources"
  type        = map(string)
  default     = {}
  nullable    = false
}
