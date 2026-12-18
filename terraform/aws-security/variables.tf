variable "aws_profile" {
  type        = string
  description = "AWS CLI profile with administrator rights on the account (temporary credentials from `aws login --profile <name>`)."
  default     = "pragmatic-admin"
}

variable "aws_home_region" {
  type        = string
  description = "Default region of the AWS provider, for global API calls only."
  default     = "us-east-1"
}

variable "guardduty_regions" {
  type        = set(string)
  description = <<-EOT
    Regions where GuardDuty is enabled. It must list every region enabled on the
    account: a region left out is a blind spot for stolen credentials. The
    `guardduty_covers_all_regions` check warns when they differ.
  EOT
  default = [
    "ap-northeast-1",
    "ap-northeast-2",
    "ap-northeast-3",
    "ap-south-1",
    "ap-southeast-1",
    "ap-southeast-2",
    "ca-central-1",
    "eu-central-1",
    "eu-north-1",
    "eu-west-1",
    "eu-west-2",
    "eu-west-3",
    "sa-east-1",
    "us-east-1",
    "us-east-2",
    "us-west-1",
    "us-west-2",
  ]
}

variable "guardduty_finding_publishing_frequency" {
  type        = string
  description = "How often updated findings are exported to EventBridge (FIFTEEN_MINUTES, ONE_HOUR or SIX_HOURS). New findings are always exported within about 5 minutes."
  default     = "FIFTEEN_MINUTES"
}

variable "guardduty_features" {
  type = map(object({
    status                   = string
    additional_configuration = optional(map(string), {})
  }))
  description = <<-EOT
    GuardDuty protection plans, applied identically in every region, keyed by
    feature name, with the status (ENABLED or DISABLED) of the feature and of
    each of its additional configurations.

    The foundational sources (CloudTrail management events, VPC flow logs, DNS
    logs) are always on and cannot be managed as features. Features absent
    from this map are left as AWS sets them (EKS_RUNTIME_MONITORING is
    superseded by RUNTIME_MONITORING and deliberately left out, as is
    AI_ANALYST, see below).

    Removing a key does not change the feature in AWS (the resource's delete
    is a no-op): set its status to DISABLED instead.
  EOT
  default = {
    S3_DATA_EVENTS         = { status = "ENABLED" }
    EKS_AUDIT_LOGS         = { status = "ENABLED" }
    EBS_MALWARE_PROTECTION = { status = "ENABLED" }
    LAMBDA_NETWORK_LOGS    = { status = "ENABLED" }
    RDS_LOGIN_EVENTS = {
      status                   = "ENABLED"
      additional_configuration = { RDS_DATA_RISK = "ENABLED" }
    }
    # Needs an agent on EC2/ECS/EKS, and this account runs none.
    RUNTIME_MONITORING = {
      status = "DISABLED"
      additional_configuration = {
        EKS_ADDON_MANAGEMENT         = "DISABLED"
        ECS_FARGATE_AGENT_MANAGEMENT = "DISABLED"
        EC2_AGENT_MANAGEMENT         = "DISABLED"
      }
    }
    # Billed per analysed request/finding; no AI workload on this account.
    AI_PROTECTION = { status = "DISABLED" }
    # AI_ANALYST is deliberately absent: GetDetector reports it in every
    # region, but UpdateDetector rejects it ("provided feature names are
    # invalid") where it is not offered (7 of the 17 regions in December 2026),
    # and it defaults to DISABLED.
  }
}
