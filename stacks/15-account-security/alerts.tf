# ---------------------------------------------------------------------------
# Security alert topic
#
# Everything in this stack that can page, pages here: CloudTrail-derived
# alarms, GuardDuty findings, Security Hub findings, Config non-compliance,
# Access Analyzer findings. It is deliberately not the workload's alert topic.
# A database running hot and a root login are different pages for different
# people, and putting both on one topic means one of the two groups learns to
# ignore it.
# ---------------------------------------------------------------------------

resource "aws_sns_topic" "security" {
  name              = "${var.name}-alerts"
  display_name      = "${var.name} security alerts"
  kms_master_key_id = aws_kms_key.security.arn

  tags = { Name = "${var.name}-alerts", protected = "true" }
}

data "aws_iam_policy_document" "topic" {
  statement {
    sid    = "OwnerFullControl"
    effect = "Allow"

    actions = [
      "SNS:Publish",
      "SNS:Subscribe",
      "SNS:GetTopicAttributes",
      "SNS:SetTopicAttributes",
      "SNS:ListSubscriptionsByTopic",
    ]

    resources = [aws_sns_topic.security.arn]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.account_id}:root"]
    }
  }

  statement {
    sid       = "CloudWatchAlarms"
    effect    = "Allow"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.security.arn]

    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceAccount"
      values   = [var.account_id]
    }
  }

  # EventBridge carries every finding source. Scoped to rules in this account
  # so another account's bus cannot publish here.
  statement {
    sid       = "EventBridgeRules"
    effect    = "Allow"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.security.arn]

    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceAccount"
      values   = [var.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "security" {
  arn    = aws_sns_topic.security.arn
  policy = data.aws_iam_policy_document.topic.json
}

resource "aws_sns_topic_subscription" "email" {
  for_each = toset(var.alert_emails)

  topic_arn = aws_sns_topic.security.arn
  protocol  = "email"
  endpoint  = each.value
}
