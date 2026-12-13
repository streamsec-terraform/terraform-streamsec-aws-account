# One root: the organization, the log buckets in the log archive account, and EKS audit logs.
# Before the first apply, turn on StackSets trusted access in the management account:
#   aws cloudformation activate-organizations-access

# Credentials of the management account.
provider "aws" {
  region = "us-east-1"
}

# The log archive account, which holds the log buckets.
provider "aws" {
  alias  = "log_archive"
  region = "us-east-1"
  assume_role {
    role_arn = "arn:aws:iam::111111111111:role/OrganizationAccountAccessRole"
  }
}

provider "streamsec" {
  host         = "xxxxx.streamsec.io"
  username     = "xxxxx@example.com"
  password     = "xxxxxxxxxxxx"
  workspace_id = "xxxxxxxxxxxx"
}

# 1. The organization: posture scan and real-time for every account in the OUs.
module "organization" {
  source = "../../modules/organization"

  organizational_units = ["Production", "Staging"]
  realtime_regions     = ["us-east-1", "eu-west-1"]
}

# 2. Log sources of the organization: the central buckets (organization CloudTrail, flow logs) that the
#    accounts of the OUs write to, in the log archive account. wait_for, not depends_on: depends_on replaces
#    the sources on any change of the organization module.
module "log_sources" {
  source = "../../modules/log-source"

  bucket_names = ["org-cloudtrail-logs", "vpc-flow-logs"]
  providers    = { aws = aws.log_archive }
  wait_for     = module.organization.ready_id
}

# 3. EKS audit logs of the organization: one source for the EKS clusters of every account in the OUs.
module "eks_audit_logs" {
  source = "../../modules/eks-audit-logs"

  organizational_units = ["Production", "Staging"]
  organization_id      = module.organization.organization_id
  regions              = ["us-east-1", "eu-west-1"]
  wait_for             = module.organization.ready_id
}
