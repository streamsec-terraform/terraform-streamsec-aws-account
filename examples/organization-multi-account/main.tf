# Onboards an AWS organization to Stream Security, with log buckets in more than one account and region:
#   1. the organization: posture scan and real-time for every account in the OUs,
#   2. its log sources: buckets of the log archive account (two regions) and of a security account,
#   3. its EKS audit logs: the EKS clusters of every account in the OUs, in two regions.
# For one central log archive account, see examples/organization.
#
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

# A security account, which holds the WAF logs.
provider "aws" {
  alias  = "security"
  region = "us-east-1"
  assume_role {
    role_arn = "arn:aws:iam::333333333333:role/OrganizationAccountAccessRole"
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
  realtime_regions     = ["us-east-1", "eu-west-1"]
  regions_to_skip      = ["ap-south-1"]
  excluded_account_ids = ["222222222222"] # not scanned (or included_account_ids: scan only these)
  exclude_account_tags = { "streamsec-scan" = "false" }
}

# 2. Log sources of the organization. One module block per settings, account and region; each bucket becomes
#    one log source. wait_for, not depends_on: depends_on replaces the sources on any change of the organization
#    module. While wait_for is set, set kms_key_arn for buckets with a customer managed KMS key.

# The organization CloudTrail bucket, encrypted with a customer managed key: read only the CloudTrail folder.
module "cloudtrail_logs" {
  source = "../../modules/log-source"

  bucket_names = ["org-cloudtrail-logs"]
  read         = "only"
  folders      = ["AWSLogs/o-xxxxxxxxxx/"]
  kms_key_arn  = "arn:aws:kms:us-east-1:111111111111:key/00000000-0000-0000-0000-000000000000"
  providers    = { aws = aws.log_archive }
  wait_for     = module.organization.ready_id
}

# VPC flow logs and load balancer logs in us-east-1, without the test folder.
module "network_logs_us" {
  source = "../../modules/log-source"

  bucket_names = ["vpc-flow-logs-us", "alb-logs-us"]
  read         = "skip"
  folders      = ["test/"]
  providers    = { aws = aws.log_archive }
  wait_for     = module.organization.ready_id
}

# VPC flow logs in eu-west-1: the same account, another region.
module "network_logs_eu" {
  source = "../../modules/log-source"

  bucket_names  = ["vpc-flow-logs-eu"]
  bucket_region = "eu-west-1"
  providers     = { aws = aws.log_archive }
  wait_for      = module.organization.ready_id
}

# WAF logs in the security account: another account, so another AWS provider.
module "waf_logs" {
  source = "../../modules/log-source"

  bucket_names = ["aws-waf-logs-security"]
  providers    = { aws = aws.security }
  wait_for     = module.organization.ready_id
}

# 3. EKS audit logs of the organization.
module "eks_audit_logs" {
  source = "../../modules/eks-audit-logs"

  organizational_units = ["Production", "Staging"]
  organization_id      = module.organization.organization_id
  regions              = ["us-east-1", "eu-west-1"]
  wait_for             = module.organization.ready_id
}
