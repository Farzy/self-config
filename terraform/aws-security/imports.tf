# Adoption of the detectors created by hand on 2026-11-01. The detector ID is
# looked up in each region, so nothing account-specific is committed. Once the
# first apply has imported them, these blocks are no-ops. Delete this file
# before adding a region without a detector: the data source fails there.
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
