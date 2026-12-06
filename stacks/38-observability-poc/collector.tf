# ---------------------------------------------------------------------------
# Collector (proposal steps 2, 3 and 4)
#
# EventBridge Scheduler starts the function every five minutes. The function
# runs one Logs Insights query over the application log groups, keeps up to
# max_lines matching lines, and only when there are lines asks Bedrock for a
# finding. The source is zipped from lambda/ at plan time: a change to the
# Python is a change to the function, with no build step.
# ---------------------------------------------------------------------------

data "archive_file" "collector" {
  type        = "zip"
  output_path = "${path.module}/.build/collector.zip"

  source {
    content  = file("${path.module}/lambda/collector/handler.py")
    filename = "handler.py"
  }

  source {
    content  = file("${path.module}/lambda/common/obs_common.py")
    filename = "obs_common.py"
  }
}

resource "aws_cloudwatch_log_group" "collector" {
  name              = "/aws/lambda/${local.name}-collector"
  retention_in_days = local.log_retention_days
  kms_key_id        = aws_kms_key.this.arn

  tags = local.common_tags
}

# Read-only everywhere except the hand-off to the writer. This is the
# proposal's UrbaniCollectorExecutionRole.
data "aws_iam_policy_document" "collector" {
  source_policy_documents = [data.aws_iam_policy_document.table_encryption.json]

  statement {
    sid       = "OwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.collector.arn}:*"]
  }

  statement {
    sid       = "DiscoverLogGroups"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["*"]
  }

  statement {
    sid       = "QueryApplicationLogs"
    actions   = ["logs:StartQuery"]
    resources = local.log_group_arns
  }

  # Neither call supports a resource-level condition.
  statement {
    sid       = "ReadQueryResults"
    actions   = ["logs:GetQueryResults", "logs:StopQuery"]
    resources = ["*"]
  }

  statement {
    sid       = "AskTheModel"
    actions   = ["bedrock:InvokeModel"]
    resources = local.bedrock_model_arns
  }

  statement {
    sid       = "ApplyGuardrail"
    actions   = ["bedrock:ApplyGuardrail"]
    resources = [aws_bedrock_guardrail.this.guardrail_arn]
  }

  statement {
    sid       = "PatternMemory"
    actions   = ["dynamodb:Query"]
    resources = [aws_dynamodb_table.alerts.arn]
  }

  # The daily cap reads back the function's own ModelCalls metric.
  statement {
    sid       = "DailyCap"
    actions   = ["cloudwatch:GetMetricStatistics"]
    resources = ["*"]
  }

  statement {
    sid       = "HandToWriter"
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.writer.arn]
  }
}

resource "aws_iam_role" "collector" {
  name               = "${local.name}-collector"
  description        = "Execution role of the telemetry collector: read logs, ask Bedrock, hand findings to the writer."
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json

  tags = local.common_tags
}

resource "aws_iam_role_policy" "collector" {
  name   = "collect-and-analyse"
  role   = aws_iam_role.collector.id
  policy = data.aws_iam_policy_document.collector.json
}

resource "aws_lambda_function" "collector" {
  function_name = "${local.name}-collector"
  description   = "UrbaniTelemetryCollectorFn: queries the application log groups for errors and asks Bedrock, through the guardrail, for an evidence-based finding."
  role          = aws_iam_role.collector.arn

  runtime       = "python3.13"
  architectures = ["arm64"]
  handler       = "handler.lambda_handler"

  filename         = data.archive_file.collector.output_path
  source_code_hash = data.archive_file.collector.output_base64sha256

  timeout     = var.collector_timeout_seconds
  memory_size = 256

  environment {
    variables = {
      LOG_GROUP_PREFIX            = local.log_group_prefix
      LOG_GROUP_SUFFIX            = var.log_group_suffix
      LOG_GROUPS                  = join(",", var.log_groups)
      WINDOW_MINUTES              = tostring(var.window_minutes)
      OVERLAP_SECONDS             = tostring(var.overlap_seconds)
      MAX_LINES                   = tostring(var.max_lines)
      MAX_LINE_CHARS              = tostring(var.max_line_chars)
      ERROR_PATTERN               = var.error_pattern
      MODEL_ID                    = var.model_id
      FALLBACK_MODEL_ID           = coalesce(var.fallback_model_id, "")
      MAX_TOKENS                  = tostring(var.max_tokens)
      TEMPERATURE                 = tostring(var.temperature)
      TOP_P                       = tostring(var.top_p)
      GUARDRAIL_ID                = aws_bedrock_guardrail.this.guardrail_id
      GUARDRAIL_VERSION           = aws_bedrock_guardrail_version.this.version
      TABLE_NAME                  = aws_dynamodb_table.alerts.name
      WRITER_FUNCTION_NAME        = aws_lambda_function.writer.function_name
      MAX_MODEL_CALLS_PER_RUN     = tostring(var.max_model_calls_per_run)
      MAX_MODEL_CALLS_PER_DAY     = tostring(var.max_model_calls_per_day)
      RECURRENCE_COOLDOWN_MINUTES = tostring(var.recurrence_cooldown_minutes)
      METRIC_NAMESPACE            = local.metric_namespace
    }
  }

  tags = merge(local.common_tags, { Name = "${local.name}-collector", proposal = "UrbaniTelemetryCollectorFn" })

  depends_on = [aws_cloudwatch_log_group.collector, aws_iam_role_policy.collector]
}

# A missed window is not worth a retry: the next run is five minutes away
# and the window overlaps by overlap_seconds anyway.
resource "aws_lambda_function_event_invoke_config" "collector" {
  function_name                = aws_lambda_function.collector.function_name
  maximum_retry_attempts       = 0
  maximum_event_age_in_seconds = 120
}

# ---------------------------------------------------------------------------
# Schedule
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = "${local.name}-scheduler"
  description        = "Lets EventBridge Scheduler start the collector."
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json

  tags = local.common_tags
}

data "aws_iam_policy_document" "scheduler" {
  statement {
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.collector.arn, "${aws_lambda_function.collector.arn}:*"]
  }
}

resource "aws_iam_role_policy" "scheduler" {
  name   = "invoke-collector"
  role   = aws_iam_role.scheduler.id
  policy = data.aws_iam_policy_document.scheduler.json
}

resource "aws_scheduler_schedule" "collector" {
  name        = "${local.name}-collector"
  description = "Starts the telemetry collector. ${var.collector_enabled ? "Enabled" : "Disabled"} by collector_enabled."

  schedule_expression          = var.collector_schedule
  schedule_expression_timezone = "UTC"
  state                        = var.collector_enabled ? "ENABLED" : "DISABLED"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.collector.arn
    role_arn = aws_iam_role.scheduler.arn
    input    = jsonencode({ source = "scheduler" })

    retry_policy {
      maximum_retry_attempts       = 0
      maximum_event_age_in_seconds = 60
    }
  }
}
