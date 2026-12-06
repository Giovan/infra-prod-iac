# ---------------------------------------------------------------------------
# Alert topic
#
# One topic per environment carries everything: CloudWatch alarms, the budget
# thresholds and the cost anomaly subscription. Keeping them together means
# there is exactly one place to point a pager, a Slack webhook or a Chatbot
# channel at later.
# ---------------------------------------------------------------------------

data "aws_partition" "current" {}

locals {
  tags = merge(var.tags, { module = "observability" })

  topic_arn = var.create_topic ? aws_sns_topic.alerts[0].arn : var.existing_topic_arn

  # Whether a topic exists, decided without reading its ARN. The ARN of a topic
  # being created is unknown until apply, so `topic_arn != null` cannot gate a
  # count; these two inputs can, and they mean the same thing.
  has_topic = var.create_topic || var.existing_topic_arn != null

  alarm_actions = local.has_topic ? [local.topic_arn] : []

  # Alarms carry both actions: a resolved alarm that never says so is how a
  # dashboard ends up permanently red.
  ok_actions = local.alarm_actions

  th = var.thresholds

  # asg_max_size, not autoscaling_group_name: the name is generated at apply
  # time and cannot decide whether the alarm exists, while the size comes
  # straight from a variable.
  ec2_mode = var.ecs != null && var.ecs.asg_max_size != null
}

resource "aws_sns_topic" "alerts" {
  count = var.create_topic ? 1 : 0

  name              = "${var.name}-alerts"
  display_name      = "${var.name} alerts"
  kms_master_key_id = var.kms_key_arn

  tags = merge(local.tags, { Name = "${var.name}-alerts" })
}

data "aws_iam_policy_document" "topic" {
  count = var.create_topic ? 1 : 0

  statement {
    sid       = "OwnerFullControl"
    effect    = "Allow"
    actions   = ["SNS:Publish", "SNS:Subscribe", "SNS:GetTopicAttributes", "SNS:SetTopicAttributes", "SNS:ListSubscriptionsByTopic"]
    resources = [aws_sns_topic.alerts[0].arn]

    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${var.account_id}:root"]
    }
  }

  statement {
    sid       = "CloudWatchAlarms"
    effect    = "Allow"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.alerts[0].arn]

    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }

    # Without this any account's alarms could publish here.
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceAccount"
      values   = [var.account_id]
    }
  }

  statement {
    sid       = "BudgetsAndCostAnomalies"
    effect    = "Allow"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.alerts[0].arn]

    principals {
      type = "Service"
      identifiers = [
        "budgets.amazonaws.com",
        "costalerts.amazonaws.com",
      ]
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.alerts[0].arn]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  count = var.create_topic ? 1 : 0

  arn    = aws_sns_topic.alerts[0].arn
  policy = data.aws_iam_policy_document.topic[0].json
}

# Each of these arrives as a confirmation email that somebody has to click.
# Terraform reports the subscription as created either way, so an unconfirmed
# address looks healthy in the plan and is silent in practice.
resource "aws_sns_topic_subscription" "email" {
  for_each = var.create_topic ? toset(var.alert_emails) : toset([])

  topic_arn = aws_sns_topic.alerts[0].arn
  protocol  = "email"
  endpoint  = each.value
}
