# ---------------------------------------------------------------------------
# Watching the watcher, and paying for it
#
# Alarms land on the platform's alert topic, next to everything else that
# pages. The budget covers the four services the proof of concept bills to;
# a budget scoped by tag would be cleaner but this linked account cannot
# activate cost allocation tags, so the filter is by service.
# ---------------------------------------------------------------------------

locals {
  alarms_enabled = var.alarm_on_errors && length(local.alarm_actions) > 0

  function_names = {
    collector = aws_lambda_function.collector.function_name
    writer    = aws_lambda_function.writer.function_name
    api       = aws_lambda_function.api.function_name
  }
}

resource "aws_cloudwatch_metric_alarm" "lambda_errors" {
  for_each = local.alarms_enabled ? local.function_names : {}

  alarm_name        = "${local.name}-${each.key}-errors"
  alarm_description = "The ${each.key} function of the observability proof of concept failed in the last 15 minutes."

  namespace   = "AWS/Lambda"
  metric_name = "Errors"
  dimensions  = { FunctionName = each.value }

  statistic           = "Sum"
  period              = 900
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = local.common_tags
}

# The loop stopped: no collector run in 30 minutes while the schedule is on.
resource "aws_cloudwatch_metric_alarm" "collector_silent" {
  count = local.alarms_enabled && var.collector_enabled ? 1 : 0

  alarm_name        = "${local.name}-collector-silent"
  alarm_description = "The observability collector has not run in 30 minutes although its schedule is enabled."

  namespace   = "AWS/Lambda"
  metric_name = "Invocations"
  dimensions  = { FunctionName = aws_lambda_function.collector.function_name }

  statistic           = "Sum"
  period              = 1800
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "writer_dlq" {
  count = local.alarms_enabled ? 1 : 0

  alarm_name        = "${local.name}-writer-dlq"
  alarm_description = "A finding could not be stored after retries and is waiting in the writer's dead-letter queue."

  namespace   = "AWS/SQS"
  metric_name = "ApproximateNumberOfMessagesVisible"
  dimensions  = { QueueName = aws_sqs_queue.writer_dlq.name }

  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "api_5xx" {
  count = local.alarms_enabled ? 1 : 0

  alarm_name        = "${local.name}-api-5xx"
  alarm_description = "The observability dashboard API returned a server error."

  namespace   = "AWS/ApiGateway"
  metric_name = "5XXError"
  dimensions = {
    ApiName = aws_api_gateway_rest_api.this.name
    Stage   = aws_api_gateway_stage.this.stage_name
  }

  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = local.common_tags
}

# ---------------------------------------------------------------------------
# Budget: the proposal's $50 / $100 alerts, as 50 % and 100 % of one limit,
# plus a forecast so the month is caught before it ends.
# ---------------------------------------------------------------------------

locals {
  budget_notifications = {
    actual-50    = { type = "ACTUAL", threshold = 50 }
    actual-100   = { type = "ACTUAL", threshold = 100 }
    forecast-100 = { type = "FORECASTED", threshold = 100 }
  }
  budget_subscribed = length(local.alarm_actions) > 0 || length(var.budget_emails) > 0
}

resource "aws_budgets_budget" "poc" {
  count = var.poc_budget_usd > 0 && local.budget_subscribed ? 1 : 0

  name         = "${local.name}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.poc_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_filter {
    name   = "Service"
    values = ["Amazon Bedrock", "AWS Lambda", "Amazon DynamoDB", "Amazon API Gateway"]
  }

  dynamic "notification" {
    for_each = local.budget_notifications

    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value.threshold
      threshold_type             = "PERCENTAGE"
      notification_type          = notification.value.type
      subscriber_sns_topic_arns  = length(local.alarm_actions) > 0 ? local.alarm_actions : null
      subscriber_email_addresses = length(var.budget_emails) > 0 ? var.budget_emails : null
    }
  }

  tags = local.common_tags
}

# ---------------------------------------------------------------------------
# What the dashboard may do
#
# The custom dashboard (React + Node) is an application, deployed like any
# other through stacks/30-app once its image exists. This is the policy its
# task role attaches (extra_task_policy_arns in its tfvars): read alerts,
# read logs, ask the model through the guardrail. Nothing it can write.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "dashboard" {
  source_policy_documents = [data.aws_iam_policy_document.table_encryption.json]

  statement {
    sid       = "ReadAlerts"
    actions   = ["dynamodb:Query", "dynamodb:Scan", "dynamodb:GetItem", "dynamodb:DescribeTable"]
    resources = [aws_dynamodb_table.alerts.arn, "${aws_dynamodb_table.alerts.arn}/index/*"]
  }

  statement {
    sid       = "DiscoverLogGroups"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["*"]
  }

  statement {
    sid       = "ReadApplicationLogs"
    actions   = ["logs:FilterLogEvents", "logs:GetLogEvents", "logs:DescribeLogStreams", "logs:StartQuery"]
    resources = concat(local.log_group_arns, local.log_group_stream_arns)
  }

  statement {
    sid       = "ReadQueryResults"
    actions   = ["logs:GetQueryResults", "logs:StopQuery"]
    resources = ["*"]
  }

  statement {
    sid       = "AskTheModel"
    actions   = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
    resources = local.bedrock_model_arns
  }

  statement {
    sid       = "ApplyGuardrail"
    actions   = ["bedrock:ApplyGuardrail"]
    resources = [aws_bedrock_guardrail.this.guardrail_arn]
  }

  statement {
    sid       = "ReadMetrics"
    actions   = ["cloudwatch:GetMetricData", "cloudwatch:GetMetricStatistics", "cloudwatch:ListMetrics"]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "dashboard" {
  name        = "${local.name}-dashboard-readonly"
  description = "Read-only access for the observability dashboard: alerts table, application logs, Bedrock through the guardrail."
  policy      = data.aws_iam_policy_document.dashboard.json

  tags = local.common_tags
}
