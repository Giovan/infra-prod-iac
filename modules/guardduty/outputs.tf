output "detector_id" {
  description = "Detector id. An organization delegated administrator adopts this detector rather than creating a second one."
  value       = aws_guardduty_detector.this.id
}

output "detector_arn" {
  description = "Detector ARN."
  value       = aws_guardduty_detector.this.arn
}
