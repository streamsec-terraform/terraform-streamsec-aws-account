# Onboards an AWS organization to Stream Security, in one root:
#   1. the organization: posture scan and real-time for every account in the OUs,
#   2. its log sources: the log buckets of one central log archive account, as a plain list,
#   3. its EKS audit logs: the EKS clusters of every account in the OUs.
# For buckets in more than one account or region, see examples/organization-multi-account.
#
# Before the first apply, turn on StackSets trusted access in the management account:
#   aws cloudformation activate-organizations-access

# Credentials of the management account.
provider "aws" {
  region = "us-east-1"
}

# The central log archive account, which holds the log buckets.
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

# 1. The organization.
module "organization" {
  source = "../../modules/organization"

  organizational_units = ["Production", "Staging"]
  realtime_regions     = ["us-east-1"]
}

# 2. Log sources of the organization: list the buckets; each one becomes a log source.
#    wait_for, not depends_on: depends_on replaces the sources on any change of the organization module.
#    While wait_for is set, set kms_key_arn if the buckets use a customer managed KMS key.
module "log_sources" {
  source = "../../modules/log-source"

  bucket_names = ["org-cloudtrail-logs", "vpc-flow-logs", "alb-logs", "aws-waf-logs"]
  providers    = { aws = aws.log_archive }
  wait_for     = module.organization.ready_id
}

# 3. EKS audit logs of the organization.
module "eks_audit_logs" {
  source = "../../modules/eks-audit-logs"

  organizational_units = ["Production", "Staging"]
  organization_id      = module.organization.organization_id
  regions              = ["us-east-1"]
  wait_for             = module.organization.ready_id
}
