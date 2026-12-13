# The organization and its EKS audit logs, in one root.
# Before the first apply, turn on StackSets trusted access in the management account:
#   aws cloudformation activate-organizations-access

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

# The organization: posture scan and real-time for every account in the OUs.
module "organization" {
  source = "../../modules/organization"

  organizational_units = ["Production", "Staging"]
  realtime_regions     = ["us-east-1", "eu-west-1"]
}

# EKS audit logs of the organization: one source for the EKS clusters of every account in the OUs.
# wait_for, not depends_on: depends_on replaces the source on any change of the organization module.
module "eks_audit_logs" {
  source = "../../modules/eks-audit-logs"

  organizational_units = ["Production", "Staging"]
  organization_id      = module.organization.organization_id
  regions              = ["us-east-1", "eu-west-1"]
  wait_for             = module.organization.ready_id
}
