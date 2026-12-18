output "guardduty_detector_ids" {
  description = "GuardDuty detector ID in each region."
  value       = { for region, detector in aws_guardduty_detector.this : region => detector.id }
}
