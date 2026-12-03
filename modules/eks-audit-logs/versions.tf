terraform {
  required_version = ">= 1.2"

  required_providers {
    streamsec = {
      source  = "streamsec-terraform/streamsec"
      version = ">= 1.16.0"
    }
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0" # resource-level region
    }
  }
}
