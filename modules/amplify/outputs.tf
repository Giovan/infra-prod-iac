output "app_id" {
  description = "Amplify app id."
  value       = aws_amplify_app.this.id
}

output "app_arn" {
  description = "Amplify app ARN."
  value       = aws_amplify_app.this.arn
}

output "default_domain" {
  description = "The app's default *.amplifyapp.com domain."
  value       = aws_amplify_app.this.default_domain
}

output "branch_name" {
  description = "The served branch name."
  value       = aws_amplify_branch.this.branch_name
}

output "branch_url" {
  description = "The branch's default URL (https on the amplifyapp.com subdomain)."
  value       = "https://${aws_amplify_branch.this.branch_name}.${aws_amplify_app.this.default_domain}"
}

output "custom_domain" {
  description = "The associated custom domain, if any."
  value       = var.domain_name
}
