output "app_id" {
  description = "Amplify app id."
  value       = module.amplify.app_id
}

output "app_arn" {
  description = "Amplify app ARN."
  value       = module.amplify.app_arn
}

output "default_domain" {
  description = "The app's default *.amplifyapp.com domain."
  value       = module.amplify.default_domain
}

output "branch_url" {
  description = "The served branch URL."
  value       = module.amplify.branch_url
}

output "custom_domain" {
  description = "Custom domain, if associated."
  value       = module.amplify.custom_domain
}
