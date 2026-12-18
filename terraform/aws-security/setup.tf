# Root module for the security baseline of the personal AWS account used to
# archive ~/src (alias `pragmatic-source`). It is deliberately separate from the
# root module in `terraform/`: it needs AWS credentials, which are short-lived
# (`aws login`), and a GCP/Scaleway plan must not depend on them.
#
# See docs/aws-guardduty.md for the design, the cost analysis and the procedure.

terraform {
  required_version = ">= 1.14.8"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # 6.x is required: every regional resource takes a `region` argument, so
      # one provider block covers all 17 regions instead of one alias per region.
      version = "~> 6.0"
    }
  }

  # Same bucket as the main root module, under its own prefix, so the two
  # states never lock each other.
  backend "gcs" {
    bucket = "farzad-infrastructure"
    prefix = "terraform/aws-security"
  }
}

provider "aws" {
  profile = var.aws_profile
  # Only used for global calls (STS, EC2 DescribeRegions); every GuardDuty
  # resource sets its own region.
  region = var.aws_home_region

  default_tags {
    tags = {
      managed-by = "terraform"
      repository = "self-config"
      stack      = "aws-security"
    }
  }
}
