# ---------------------------------------------------------------------------
# Account security baseline
#
# Applied once per account, before the workload. Five modules, each one
# answering a question the workload stack cannot answer about itself:
#
#   account-hardening   Could this mistake even be made here?
#   cloudtrail          Who did what, and can that record be erased?
#   guardduty           Is any of it an attack?
#   aws-config          What did everything look like, and does it comply?
#   security-hub        How are we doing, in one place, against a standard?
#
# Everything in it can be switched off by an administrator of this account,
# which is exactly the threat model for an account with adversaries. The
# organization-level controls in stacks/40-organization-guardrails exist so
# that switching these off is denied from inside the account and visible from
# outside it. Both layers; this one is the fast, local one.
# ---------------------------------------------------------------------------

locals {
  # Identity Center roles: /aws-reserved/sso.amazonaws.com/<home region>/AWSReservedSSO_<set>_<suffix>,
  # with no region segment when Identity Center lives in us-east-2. One
  # wildcard absorbs both spellings, the other the suffix.
  administrator_arn_patterns = concat(
    [for ps in var.administrator_permission_sets : "arn:aws:iam::${var.account_id}:role/aws-reserved/sso.amazonaws.com/*AWSReservedSSO_${ps}_*"],
    var.administrator_principal_arns,
  )

  common_tags = merge(var.tags, {
    managed_by = "terraform"
    stack      = "15-account-security"
  })
}

module "account_hardening" {
  source = "../../modules/account-hardening"

  name            = var.name
  alert_topic_arn = aws_sns_topic.security.arn
  enable_alerts   = true
  account_alias   = var.account_alias

  enable_access_analyzer = var.enable_access_analyzer

  tags = local.common_tags
}

module "cloudtrail" {
  source = "../../modules/cloudtrail"

  name       = var.name
  region     = var.region
  account_id = var.account_id

  kms_key_arn     = aws_kms_key.security.arn
  alert_topic_arn = aws_sns_topic.security.arn

  log_retention_days = var.log_retention_days
  object_lock_mode   = var.trail_object_lock_mode
  object_lock_days   = var.trail_object_lock_days

  s3_data_event_bucket_arns    = var.trail_s3_data_event_bucket_arns
  enable_network_change_alarms = var.enable_network_change_alarms
  unauthorized_calls_threshold = var.unauthorized_calls_threshold

  # The roles that run this stack may change the bucket's default retention;
  # nobody else can, and nobody at all can delete the bucket or its policy.
  lock_administrator_arn_patterns = local.administrator_arn_patterns

  tags = local.common_tags

  # The key policy names the trail's ARN; the trail must not race the policy.
  depends_on = [aws_kms_key.security, aws_sns_topic_policy.security]
}

module "guardduty" {
  source = "../../modules/guardduty"
  count  = var.enable_guardduty ? 1 : 0

  name            = var.name
  alert_topic_arn = aws_sns_topic.security.arn
  enable_alerts   = true

  min_alert_severity        = var.guardduty_min_alert_severity
  enable_runtime_monitoring = var.enable_guardduty_runtime_monitoring

  tags = local.common_tags

  depends_on = [aws_sns_topic_policy.security]
}

module "config" {
  source = "../../modules/aws-config"
  count  = var.enable_config ? 1 : 0

  name            = var.name
  account_id      = var.account_id
  alert_topic_arn = aws_sns_topic.security.arn
  enable_alerts   = true

  tags = local.common_tags

  depends_on = [aws_sns_topic_policy.security]
}

module "security_hub" {
  source = "../../modules/security-hub"
  count  = var.enable_security_hub ? 1 : 0

  name            = var.name
  region          = var.region
  alert_topic_arn = aws_sns_topic.security.arn
  enable_alerts   = true

  tags = local.common_tags

  # Its controls are Config rules; the recorder must be running first, and
  # GuardDuty findings flow in only once the detector exists.
  depends_on = [module.config, module.guardduty, aws_sns_topic_policy.security]
}
