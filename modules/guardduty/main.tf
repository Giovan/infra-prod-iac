# ---------------------------------------------------------------------------
# GuardDuty
#
# The detector that reads what everything else records — CloudTrail, VPC flow
# logs, DNS queries, and with the features below S3 access, RDS logins and the
# processes inside the containers — and raises findings when the pattern is an
# attack rather than a workload: credentials used from a new country, a task
# talking to a known command-and-control address, a miner starting inside a
# container.
#
# An account-level detector can be deleted by an account administrator, which
# is why docs/SECURITY.md also asks for an organization-level delegated
# administrator. Until that exists this is the detector; once it does, this
# detector is simply adopted as the member.
# ---------------------------------------------------------------------------

locals {
  tags = merge(var.tags, { module = "guardduty" })

  features = {
    S3_DATA_EVENTS         = var.enable_s3_protection
    EBS_MALWARE_PROTECTION = var.enable_malware_protection
    RDS_LOGIN_EVENTS       = var.enable_rds_protection
  }
}

resource "aws_guardduty_detector" "this" {
  enable                       = true
  finding_publishing_frequency = var.finding_publishing_frequency

  tags = merge(local.tags, { Name = "${var.name}-guardduty", protected = "true" })
}

resource "aws_guardduty_detector_feature" "this" {
  for_each = local.features

  detector_id = aws_guardduty_detector.this.id
  name        = each.key
  status      = each.value ? "ENABLED" : "DISABLED"
}

# Runtime Monitoring needs to say which agents GuardDuty may manage. Fargate
# only: there is no EKS here, and the EC2 capacity mode would want the EC2
# agent added to the list.
resource "aws_guardduty_detector_feature" "runtime" {
  detector_id = aws_guardduty_detector.this.id
  name        = "RUNTIME_MONITORING"
  status      = var.enable_runtime_monitoring ? "ENABLED" : "DISABLED"

  additional_configuration {
    name   = "ECS_FARGATE_AGENT_MANAGEMENT"
    status = var.enable_runtime_monitoring ? "ENABLED" : "DISABLED"
  }

  # GuardDuty reports every agent type whether or not it was asked for. Naming
  # the other two as off keeps each plan from proposing to remove them.
  additional_configuration {
    name   = "EC2_AGENT_MANAGEMENT"
    status = "DISABLED"
  }

  additional_configuration {
    name   = "EKS_ADDON_MANAGEMENT"
    status = "DISABLED"
  }
}

# ---------------------------------------------------------------------------
# Findings to the alert topic
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_event_rule" "findings" {
  count = var.enable_alerts ? 1 : 0

  name        = "${var.name}-guardduty-findings"
  description = "GuardDuty findings at severity ${var.min_alert_severity} and above"

  event_pattern = jsonencode({
    source      = ["aws.guardduty"]
    detail-type = ["GuardDuty Finding"]
    detail = {
      severity = [{ numeric = [">=", var.min_alert_severity] }]
    }
  })

  tags = local.tags
}

resource "aws_cloudwatch_event_target" "findings" {
  count = var.enable_alerts ? 1 : 0

  rule = aws_cloudwatch_event_rule.findings[0].name
  arn  = var.alert_topic_arn

  # A readable message rather than the raw finding JSON, which is several
  # screens long. The console link goes straight to the finding.
  input_transformer {
    input_paths = {
      severity    = "$.detail.severity"
      type        = "$.detail.type"
      title       = "$.detail.title"
      description = "$.detail.description"
      account     = "$.detail.accountId"
      region      = "$.detail.region"
      id          = "$.detail.id"
      resource    = "$.detail.resource.resourceType"
    }

    input_template = <<-EOT
      "GuardDuty finding, severity <severity>: <title>"
      ""
      "Type:     <type>"
      "Resource: <resource>"
      "Account:  <account> (<region>)"
      ""
      "<description>"
      ""
      "https://<region>.console.aws.amazon.com/guardduty/home?region=<region>#/findings?fId=<id>"
    EOT
  }
}
