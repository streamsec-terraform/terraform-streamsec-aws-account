# The module with an exclusion known only after apply, as a resource's ARN is.
terraform {
  # Declared so the test file's mock providers stand in for the module's.
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
    archive = {
      source = "hashicorp/archive"
    }
    time = {
      source = "hashicorp/time"
    }
    streamsec = {
      source = "streamsec-terraform/streamsec"
    }
  }
}

variable "customer_id" {
  type = string
}

resource "terraform_data" "bucket" {}

module "scanner" {
  source = "../.."

  customer_id      = var.customer_id
  scan_data_stores = true
  data_exclusions  = ["prod", terraform_data.bucket.id]
}
