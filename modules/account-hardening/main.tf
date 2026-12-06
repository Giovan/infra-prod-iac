# ---------------------------------------------------------------------------
# Account-level defaults
#
# Settings that belong to the account rather than to any resource in it, and
# that close a class of mistake rather than one instance of it. None of them
# cost anything. Each is the answer to "how did that ever get created": the
# account would not allow it.
# ---------------------------------------------------------------------------

locals {
  tags = merge(var.tags, { module = "account-hardening" })
}

# No bucket in this account can be made public, whatever its own policy says.
# The workload stacks set the same four flags per bucket; this is the floor
# under them for the bucket somebody creates by hand.
resource "aws_s3_account_public_access_block" "this" {
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Every new EBS volume is encrypted, including the ones created by a console
# launch that never mentions a key. The workload's volumes name the workload
# key explicitly; this catches everything else with the AWS-managed one.
resource "aws_ebs_encryption_by_default" "this" {
  enabled = true
}

# IMDSv2 requires a session token before the instance metadata service will
# answer, which is what stops a server-side request forgery in an application
# from turning into that instance's IAM credentials. The bastion asks for it
# explicitly; this makes it the default for anything that does not.
resource "aws_ec2_instance_metadata_defaults" "this" {
  count = var.require_imdsv2_by_default ? 1 : 0

  http_tokens = "required"
}

# Applies to IAM users only, and this account is meant to have none. It exists
# so that if one is created anyway — by hand, in a hurry, "just for the CI" —
# it is not created with a weak password on top.
resource "aws_iam_account_password_policy" "this" {
  minimum_password_length        = var.password_minimum_length
  require_lowercase_characters   = true
  require_uppercase_characters   = true
  require_numbers                = true
  require_symbols                = true
  allow_users_to_change_password = true
  max_password_age               = var.password_max_age_days
  password_reuse_prevention      = 24
  hard_expiry                    = false
}

resource "aws_iam_account_alias" "this" {
  count = var.account_alias == null ? 0 : 1

  account_alias = var.account_alias
}

# ---------------------------------------------------------------------------
# Access Analyzer
#
# Reasons about every resource policy in the account and reports anything a
# principal outside it can reach: a bucket shared with another account, a KMS
# key a foreign role can use, a role a foreign account can assume. It is the
# check that catches what the guardrails above cannot, because a resource can
# be private and still shared.
# ---------------------------------------------------------------------------

resource "aws_accessanalyzer_analyzer" "this" {
  count = var.enable_access_analyzer ? 1 : 0

  analyzer_name = "${var.name}-external-access"
  type          = "ACCOUNT"

  tags = merge(local.tags, { Name = "${var.name}-external-access", protected = "true" })
}

resource "aws_cloudwatch_event_rule" "findings" {
  count = var.enable_access_analyzer && var.enable_alerts ? 1 : 0

  name        = "${var.name}-access-analyzer-findings"
  description = "A resource in this account became reachable from outside it"

  event_pattern = jsonencode({
    source      = ["aws.access-analyzer"]
    detail-type = ["Access Analyzer Finding"]
    detail = {
      status = ["ACTIVE"]
    }
  })

  tags = local.tags
}

resource "aws_cloudwatch_event_target" "findings" {
  count = var.enable_access_analyzer && var.enable_alerts ? 1 : 0

  rule = aws_cloudwatch_event_rule.findings[0].name
  arn  = var.alert_topic_arn

  input_transformer {
    input_paths = {
      resource  = "$.detail.resource"
      type      = "$.detail.resourceType"
      principal = "$.detail.principal"
      isPublic  = "$.detail.isPublic"
      region    = "$.detail.region"
      id        = "$.detail.id"
    }

    input_template = <<-EOT
      "IAM Access Analyzer: a <type> is reachable from outside the account"
      ""
      "Resource:  <resource>"
      "Principal: <principal>"
      "Public:    <isPublic>"
      ""
      "https://<region>.console.aws.amazon.com/access-analyzer/home?region=<region>#/findings/<id>"
    EOT
  }
}
