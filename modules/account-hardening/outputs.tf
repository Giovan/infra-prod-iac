output "access_analyzer_arn" {
  description = "Account-level Access Analyzer ARN, or null when disabled."
  value       = try(one(aws_accessanalyzer_analyzer.this).arn, null)
}

output "account_alias" {
  description = "Sign-in alias, or null when none was set."
  value       = try(one(aws_iam_account_alias.this).account_alias, null)
}
