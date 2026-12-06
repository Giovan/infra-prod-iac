output "trail_arn" {
  description = "Trail ARN."
  value       = aws_cloudtrail.this.arn
}

output "trail_name" {
  description = "Trail name, for `aws cloudtrail validate-logs --trail-arn`."
  value       = aws_cloudtrail.this.name
}

output "bucket_name" {
  description = "Bucket holding the signed log files."
  value       = aws_s3_bucket.this.id
}

output "bucket_arn" {
  description = "Bucket ARN."
  value       = aws_s3_bucket.this.arn
}

output "log_group_name" {
  description = "CloudWatch copy of the trail, which the alarms read."
  value       = aws_cloudwatch_log_group.this.name
}

output "alarm_names" {
  description = "Every alarm this module created."
  value       = [for a in aws_cloudwatch_metric_alarm.this : a.alarm_name]
}

output "validate_command" {
  description = "Verify the integrity of the delivered log files."
  value       = "aws cloudtrail validate-logs --trail-arn ${aws_cloudtrail.this.arn} --start-time $(date -u -v-1d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '1 day ago' +%Y-%m-%dT%H:%M:%SZ) --region ${var.region}"
}
