output "alert_topic_arn" {
  description = "Security alert topic. Everything in this stack pages here."
  value       = aws_sns_topic.security.arn
}

output "unconfirmed_email_addresses" {
  description = "Subscriptions still waiting for someone to click the confirmation link. Non-empty means alarms are firing into silence for those addresses."
  value       = [for s in aws_sns_topic_subscription.email : s.endpoint if s.pending_confirmation]
}

output "cloudtrail" {
  description = "Trail, bucket and the command that proves the log files have not been touched."
  value = {
    trail_arn        = module.cloudtrail.trail_arn
    bucket           = module.cloudtrail.bucket_name
    log_group        = module.cloudtrail.log_group_name
    object_lock_mode = var.trail_object_lock_mode
    validate_command = module.cloudtrail.validate_command
  }
}

output "guardduty_detector_id" {
  description = "Detector id, or null when GuardDuty is off. An organization delegated administrator adopts this detector."
  value       = try(module.guardduty[0].detector_id, null)
}

output "config" {
  description = "Recorder and rule count, or null when Config is off."
  value = var.enable_config ? {
    recorder   = module.config[0].recorder_name
    bucket     = module.config[0].bucket_name
    rule_count = length(module.config[0].rule_names)
  } : null
}

output "security_hub_standards" {
  description = "Standards Security Hub scores this account against, or null when off."
  value       = try(module.security_hub[0].standards, null)
}

output "alarm_names" {
  description = "Every CloudTrail-derived alarm."
  value       = module.cloudtrail.alarm_names
}

output "security_key_arn" {
  description = "Key encrypting the audit trail and the alert topic. No workload role can use it."
  value       = aws_kms_key.security.arn
}

output "manual_steps" {
  description = "What Terraform cannot do and a human must, once, in the console."
  value = [
    "Root user: enable a hardware MFA device, delete any root access keys, and never use it again. The root-usage alarm now pages on any use.",
    "Click the confirmation link in each alert_emails inbox; see unconfirmed_email_addresses.",
    "Run the org-level stack from the management account so these controls cannot be switched off from inside this one: see docs/SECURITY.md.",
    "After the first day, run cloudtrail.validate_command and confirm it reports every file valid.",
  ]
}

output "alarm_name_prefix" {
  description = "Prefix every alarm in this stack shares, for `aws cloudwatch describe-alarms --alarm-name-prefix`."
  value       = var.name
}

output "region" {
  description = "Home region of the baseline."
  value       = var.region
}
