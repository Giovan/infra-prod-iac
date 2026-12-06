output "organization_id" {
  description = "Organization id, which is also the prefix member accounts' logs land under."
  value       = data.aws_organizations_organization.this.id
}

output "organization_trail" {
  description = "The trail no member account can stop, and where it writes."
  value = var.enable_organization_trail ? {
    arn    = aws_cloudtrail.organization[0].arn
    bucket = aws_s3_bucket.trail[0].id
    key    = aws_kms_key.trail[0].arn
  } : null
}

output "delegated_administrators" {
  description = "Which account administers what."
  value = {
    guardduty    = var.enable_guardduty_delegation ? var.audit_account_id : null
    security_hub = var.enable_security_hub_delegation ? var.audit_account_id : null
    config       = var.enable_config_aggregator ? var.audit_account_id : null
  }
}

output "service_control_policies" {
  description = "Policy ids and where they are attached."
  value = {
    baseline          = { id = aws_organizations_policy.baseline.id, attached_to = var.attach_baseline_to_root ? ["root"] : [] }
    protect_telemetry = { id = aws_organizations_policy.protect_telemetry.id, attached_to = var.workload_ou_ids }
    regions           = { id = aws_organizations_policy.regions.id, attached_to = var.workload_ou_ids }
    workload          = { id = aws_organizations_policy.workload.id, attached_to = var.workload_ou_ids }
  }
}
