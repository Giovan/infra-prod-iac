# ---------------------------------------------------------------------------
# Security Hub
#
# One place where GuardDuty findings, Config compliance, Access Analyzer
# results and Security Hub's own control checks land together, scored against
# published standards. It is the answer to "how are we doing" that does not
# require opening five consoles, and the page an auditor asks to see.
#
# Most of its controls are Config rules underneath, so the recorder in the
# aws-config module must exist first. The calling stack orders the two.
# ---------------------------------------------------------------------------

locals {
  tags = merge(var.tags, { module = "security-hub" })

  standards = merge(
    var.enable_foundational_standard ? {
      foundational = "arn:aws:securityhub:${var.region}::standards/aws-foundational-security-best-practices/v/1.0.0"
    } : {},
    var.enable_cis_standard ? {
      cis = "arn:aws:securityhub:${var.region}::standards/cis-aws-foundations-benchmark/v/3.0.0"
    } : {},
  )
}

resource "aws_securityhub_account" "this" {
  # Standards are subscribed explicitly below, so the choice is in this file
  # rather than in whatever AWS considers default this year.
  enable_default_standards = false

  # New controls added to a subscribed standard switch on by themselves.
  auto_enable_controls = true

  # One finding per control across standards, rather than one per standard
  # per control, which is the same failure reported several times.
  control_finding_generator = "SECURITY_CONTROL"
}

resource "aws_securityhub_standards_subscription" "this" {
  for_each = local.standards

  standards_arn = each.value

  # Enabling a standard creates one Config rule per control — some two hundred
  # for the Foundational standard — and on a fresh account that runs well past
  # the provider's three-minute default, after which Terraform gives up on a
  # subscription that finishes fine a few minutes later. Wait for it instead.
  timeouts {
    create = "30m"
    delete = "30m"
  }

  depends_on = [aws_securityhub_account.this]
}

# ---------------------------------------------------------------------------
# New high and critical findings to the alert topic
#
# GuardDuty's own findings are excluded: they already reach the topic through
# the guardduty module, faster, and the same finding twice trains people to
# delete both.
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_event_rule" "findings" {
  count = var.enable_alerts ? 1 : 0

  name        = "${var.name}-securityhub-findings"
  description = "New ${join("/", var.alert_severities)} Security Hub findings, excluding GuardDuty's"

  event_pattern = jsonencode({
    source      = ["aws.securityhub"]
    detail-type = ["Security Hub Findings - Imported"]
    detail = {
      findings = {
        Severity    = { Label = var.alert_severities }
        Workflow    = { Status = ["NEW"] }
        RecordState = ["ACTIVE"]
        ProductName = [{ anything-but = ["GuardDuty"] }]
      }
    }
  })

  tags = local.tags
}

resource "aws_cloudwatch_event_target" "findings" {
  count = var.enable_alerts ? 1 : 0

  rule = aws_cloudwatch_event_rule.findings[0].name
  arn  = var.alert_topic_arn

  input_transformer {
    input_paths = {
      severity    = "$.detail.findings[0].Severity.Label"
      title       = "$.detail.findings[0].Title"
      description = "$.detail.findings[0].Description"
      product     = "$.detail.findings[0].ProductName"
      account     = "$.detail.findings[0].AwsAccountId"
      region      = "$.detail.findings[0].Region"
      resource    = "$.detail.findings[0].Resources[0].Id"
    }

    input_template = <<-EOT
      "Security Hub <severity> finding from <product>: <title>"
      ""
      "Resource: <resource>"
      "Account:  <account> (<region>)"
      ""
      "<description>"
      ""
      "https://<region>.console.aws.amazon.com/securityhub/home?region=<region>#/findings"
    EOT
  }
}
