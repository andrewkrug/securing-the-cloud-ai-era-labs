# The class app's infrastructure. Run it through ../deploy.sh and ../destroy.sh, not by hand.
#
# STARTING VERSION: INSECURE ON PURPOSE. Do not copy this into production.

terraform {
  required_version = ">= 1.10"
  # The state is kept in an S3 bucket in your account. deploy.sh makes the bucket and fills in the
  # settings (bucket, key, region, encrypt, use_lockfile) when it runs "tofu init".
  backend "s3" {}
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      App       = var.app_name
      ManagedBy = "opentofu"
    }
  }
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  name       = var.app_name
  account_id = data.aws_caller_identity.current.account_id
  # The tag that marks a server as one the app may patch.
  practice_tag = "${var.app_name}:practice"
}
