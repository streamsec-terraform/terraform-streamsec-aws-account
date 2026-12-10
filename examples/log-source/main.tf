# Credentials of the bucket's account.
provider "aws" {
  region = "us-east-1"
}

provider "streamsec" {
  host         = "xxxxx.streamsec.io"
  username     = "xxxxx@example.com"
  password     = "xxxxxxxxxxxx"
  workspace_id = "xxxxxxxxxxxx"
}

module "log_source" {
  source = "../../modules/log-source"

  bucket_names = ["example-logs", "example-flow-logs"]
  read         = "only"
  folders      = ["AWSLogs/123456789012/CloudTrail", "AWSLogs/123456789012/vpcflowlogs/"]
}
