# A hub made in the same apply, its account id passed as a value that waits for it.
terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
    streamsec = {
      source = "streamsec-terraform/streamsec"
    }
  }
}

resource "terraform_data" "hub" {
  input = "stream-hub-1"
}

module "access" {
  source           = "../.."
  hub_account_id   = terraform_data.hub.output
  scan_data_stores = true
}
