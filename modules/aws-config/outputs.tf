output "recorder_name" {
  description = "Configuration recorder name."
  value       = aws_config_configuration_recorder.this.name
}

output "bucket_name" {
  description = "Bucket receiving configuration history and snapshots."
  value       = aws_s3_bucket.this.id
}

output "rule_names" {
  description = "Every managed rule this module evaluates."
  value       = [for r in aws_config_config_rule.this : r.name]
}

output "service_linked_role_arn" {
  description = "The AWSServiceRoleForConfig role the recorder runs as."
  value       = aws_iam_service_linked_role.config.arn
}
