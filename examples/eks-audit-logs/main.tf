# Credentials of the management account.
provider "aws" {
  region = "us-east-1"
}

provider "streamsec" {
  host         = "xxxxx.streamsec.io"
  username     = "xxxxx@example.com"
  password     = "xxxxxxxxxxxx"
  workspace_id = "xxxxxxxxxxxx"
}

variable "organization_id" {
  description = "Stream Security id of the connected organization."
  type        = string
  default     = null
}

module "eks_audit_logs" {
  source = "../../modules/eks-audit-logs"

  organizational_units = ["Production", "Staging"]
  organization_id      = var.organization_id
  regions              = ["us-east-1", "eu-west-1"]
}
