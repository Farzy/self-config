# AWS GuardDuty

Amazon GuardDuty watches the personal AWS account that stores the `~/src`
archives (Glacier Deep Archive). It is managed by the Terraform root module
[`terraform/aws-security/`](../terraform/aws-security/), separate from the
GCP/Scaleway root module in `terraform/`.

## Why GuardDuty, and why every region

The account holds long-term archives and almost nothing else, so its main risk
is a leaked credential, not a misconfigured workload. A stolen key is typically
used to start resources (crypto-mining, spam) in a region the owner never looks
at. GuardDuty is regional: a detector only sees the CloudTrail management
events, VPC flow logs and DNS queries of its own region. A region without a
detector is a blind spot, so GuardDuty runs in **all 17 regions enabled on the
account**, not only in `eu-west-1` where the archive bucket lives.

The `guardduty_covers_all_regions` check block warns at every plan when the
list in `var.guardduty_regions` differs from the regions enabled on the account
(for example after an opt-in region is enabled).

## What is managed

| Resource | Count | Notes |
|---|---|---|
| `aws_guardduty_detector` | 1 per region | `enable = true`, findings exported every 15 minutes. |
| `aws_guardduty_detector_feature` | 7 per region | Protection plans, identical in every region (`var.guardduty_features`). |

Protection plans:

| Feature | Status | Rationale |
|---|---|---|
| CloudTrail, VPC flow logs, DNS logs | always on | Foundational sources; not manageable as features. |
| `S3_DATA_EVENTS` | enabled | Detects anomalous access to the archive bucket. Its only real cost (see below). |
| `EKS_AUDIT_LOGS`, `EBS_MALWARE_PROTECTION`, `LAMBDA_NETWORK_LOGS`, `RDS_LOGIN_EVENTS` (+ `RDS_DATA_RISK`) | enabled | Billed per use: free while the account runs no EKS, EC2, Lambda or RDS. They cover an attacker who starts such resources. |
| `RUNTIME_MONITORING` | disabled | Needs an agent on EC2/ECS/EKS; nothing runs there. |
| `AI_PROTECTION` | disabled | No AI workload; billed per analysed request. |
| `AI_ANALYST` | not managed (disabled) | Listed by `GetDetector` everywhere, but `UpdateDetector` rejects it in regions where it is not offered (7 of 17 in December 2026). It defaults to disabled. |

Findings reach e-mail through the EventBridge rule `security-alert-guardduty-findings`
(severity ≥ 4), forwarded from every region to `us-east-1` and published to an
SNS topic. Those rules, the SNS topic and CloudTrail are **not yet** in
Terraform: they were created by a one-off script and are listed under
[Not managed yet](#not-managed-yet).

## Cost analysis (December 2026)

GuardDuty was enabled on 2026-11-01, with a 30-day free trial per region. The
first paid period, read from Cost Explorer (`UnblendedCost`, service
`Amazon GuardDuty`) and from `guardduty get-usage-statistics`:

| Period | Cost |
|---|---|
| 2026-11-01 → 2026-11-30 (trial) | $0.00 |
| 2026-12-01 → 2026-12-17 (estimated) | **≈ $0.015** in total |

| Region | Dec 1–17 | Main sources (usage statistics) |
|---|---|---|
| `eu-west-1` | $0.0116 | S3 data events $0.0124, CloudTrail $0.0100 |
| `eu-west-3` | $0.0022 | CloudTrail only |
| `us-west-2` | $0.0003 | |
| 14 other regions | < $0.0001 each | |

Projected run rate: **under $0.05 per month** for the whole account. Idle
regions cost a few hundredths of a cent each, which makes the blind-spot
argument above decisive. The only line that grows with use is
`S3_DATA_EVENTS` in `eu-west-1`, driven by archive uploads; even a large upload
campaign keeps it in the cents.

Decision: keep GuardDuty in every region with the plans above. Revisit only if
the monthly GuardDuty line exceeds about $1, starting with `S3_DATA_EVENTS`
(set that feature to `DISABLED`, do not drop a region).

To check the cost again:

```bash
aws ce get-cost-and-usage --profile pragmatic-admin --region us-east-1 \
  --time-period Start=2026-12-01,End=2027-01-01 --granularity MONTHLY \
  --metrics UnblendedCost --group-by Type=DIMENSION,Key=REGION \
  --filter '{"Dimensions":{"Key":"SERVICE","Values":["Amazon GuardDuty"]}}'
```

## Usage

Prerequisites: AWS credentials from `aws login` (they expire after a few
hours), and Google Application Default Credentials for the GCS state backend
(`gcloud auth application-default login`).

```bash
aws login --profile pragmatic-admin
cd terraform/aws-security
terraform init
terraform plan
terraform apply
```

The state lives in the GCS bucket `farzad-infrastructure`, prefix
`terraform/aws-security`, next to the main state but locked independently.

### Adoption of the existing detectors (done 2026-12-18)

The detectors were created by hand on 2026-11-01 and adopted by the first
apply on 2026-12-18, through `import` blocks that looked up each detector ID
with a per-region data source, so no account-specific ID was committed to this
public repository. `aws_guardduty_detector_feature` cannot be imported:
"creating" one re-sends the status already in place.

That first apply imported the 17 detectors and created the feature resources,
except `AI_ANALYST` in 7 regions (see above). The import blocks were then
removed: their data source fails in a region without a detector, which would
have prevented Terraform from recreating a deleted detector or adding a region.

A region added to `var.guardduty_regions` now gets a new detector. If GuardDuty
was already enabled there by hand, add the region to the variable, then import
the existing detector before `terraform apply` (the import address only exists
once the region is in the variable):

```bash
aws guardduty list-detectors --profile pragmatic-admin --region <region>
terraform import 'aws_guardduty_detector.this["<region>"]' '<detector-id>@<region>'
```

### Changing the configuration

- **Disable a protection plan**: set its `status` to `DISABLED` in
  `var.guardduty_features`. Removing the key does nothing in AWS (the
  resource's delete is a no-op), the feature keeps its last status.
- **Detectors cannot be destroyed by Terraform** (`prevent_destroy`): deleting
  one erases its findings history and opens a blind spot. To retire a region
  on purpose, `terraform state rm 'aws_guardduty_detector.this["<region>"]'`
  (and its features), remove it from `var.guardduty_regions`, then disable
  GuardDuty there by hand.

## Not managed yet

Created on 2026-11-01 by `~/src/_cleanup/aws-security/setup_security_alerts.py`
(outside this repository) and still outside Terraform:

- EventBridge rules `security-alert-*` in every region, the cross-region
  forwarding IAM role `eventbridge-forward-security-alerts`, and the SNS topic
  policy statement on `NotifyMe`.
- The CloudTrail trail and its log bucket (Object Lock COMPLIANCE).
- The IAM user used for archive uploads.

They are good candidates for the same root module. The SNS e-mail
subscriptions must stay out of this public repository (pass the address as a
variable, or keep the subscription manual).
