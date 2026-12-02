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

module "organization" {
  source = "../../modules/organization"

  organizational_units = ["Production", "Staging"]
  realtime_regions     = ["us-east-1", "eu-west-1"]
}
