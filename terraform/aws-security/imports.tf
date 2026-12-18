# Adoption of the detectors created by hand on 2026-11-01. The detector ID is
# looked up in each region, so nothing account-specific is committed.
#
# DELETE THIS FILE once the first apply succeeds. The data source runs on every
# plan and fails in a region without a detector, so as long as it exists
# Terraform can neither add a region nor recreate a detector deleted outside
# Terraform (for example by an attacker): the plan errors instead of showing
# `+ create`.
#
# aws_guardduty_detector_feature cannot be imported: the first apply "creates"
# each one, which only re-sends the status already in place (UpdateDetector).
data "aws_guardduty_detector" "existing" {
  for_each = var.guardduty_regions

  region = each.key
}

import {
  for_each = var.guardduty_regions

  to = aws_guardduty_detector.this[each.key]
  id = "${data.aws_guardduty_detector.existing[each.key].id}@${each.key}"
}
