output "waf_acl_arn" {
  description = "ARN of the honeypot WAF ACL attached to the ALBs."
  value       = aws_wafv2_web_acl.honeypot.arn
}

output "waf_log_group" {
  description = "CloudWatch log group receiving WAF honeypot hits."
  value       = aws_cloudwatch_log_group.waf.name
}

output "canary_instance_id" {
  description = "Instance ID of the VPC canary."
  value       = aws_instance.canary.id
}

output "canary_security_group_id" {
  description = "Security group of the VPC canary."
  value       = aws_security_group.canary.id
}

output "canary_secret_arn" {
  description = "ARN of the canary credential in Secrets Manager."
  value       = aws_secretsmanager_secret.canary.arn
}
