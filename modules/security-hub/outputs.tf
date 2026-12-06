output "account_arn" {
  description = "Security Hub hub ARN for this account."
  value       = aws_securityhub_account.this.arn
}

output "standards" {
  description = "Standards subscribed, by short name."
  value       = { for k, s in aws_securityhub_standards_subscription.this : k => s.standards_arn }
}
