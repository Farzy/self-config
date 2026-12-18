locals {
  # One entry per (region, feature) pair, for aws_guardduty_detector_feature.
  guardduty_region_features = {
    for pair in setproduct(var.guardduty_regions, keys(var.guardduty_features)) :
    "${pair[0]}/${pair[1]}" => {
      region  = pair[0]
      feature = pair[1]
    }
  }

  # Regions enabled on the account but without a detector, and the reverse,
  # for the guardduty_covers_all_regions check.
  guardduty_regions_missing = sort(setsubtract(data.aws_regions.enabled.names, var.guardduty_regions))
  guardduty_regions_extra   = sort(setsubtract(var.guardduty_regions, data.aws_regions.enabled.names))
}

# One detector per region. GuardDuty is a regional service: a detector only
# sees API calls, DNS queries and flows of its own region.
resource "aws_guardduty_detector" "this" {
  for_each = var.guardduty_regions

  region                       = each.key
  enable                       = true
  finding_publishing_frequency = var.guardduty_finding_publishing_frequency

  # Protection plans are managed by aws_guardduty_detector_feature below. The
  # deprecated `datasources` block must stay unset: it would fight with them.

  # Deleting a detector erases its findings history and opens the blind spot
  # this module exists to close. A region removed from var.guardduty_regions,
  # or `terraform destroy`, must fail instead. To retire a region on purpose,
  # `terraform state rm` it, then disable GuardDuty there by hand.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_guardduty_detector_feature" "this" {
  for_each = local.guardduty_region_features

  region      = each.value.region
  detector_id = aws_guardduty_detector.this[each.value.region].id
  name        = each.value.feature
  status      = var.guardduty_features[each.value.feature].status

  dynamic "additional_configuration" {
    for_each = var.guardduty_features[each.value.feature].additional_configuration
    content {
      name   = additional_configuration.key
      status = additional_configuration.value
    }
  }
}

# Warns (without failing) when a region is enabled on the account but missing
# from var.guardduty_regions, or listed but no longer enabled.
# Without `all_regions = true`, DescribeRegions only returns the regions
# enabled on the account.
data "aws_regions" "enabled" {}

check "guardduty_covers_all_regions" {
  assert {
    condition = length(local.guardduty_regions_missing) + length(local.guardduty_regions_extra) == 0
    error_message = "var.guardduty_regions differs from the regions enabled on the account: ${join("; ", compact([
      length(local.guardduty_regions_missing) > 0 ? "not covered: ${join(", ", local.guardduty_regions_missing)}" : "",
      length(local.guardduty_regions_extra) > 0 ? "no longer enabled: ${join(", ", local.guardduty_regions_extra)}" : "",
    ]))}."
  }
}
