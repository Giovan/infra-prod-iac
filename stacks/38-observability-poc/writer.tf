# ---------------------------------------------------------------------------
# Alert writer (proposal step 6)
#
# The only principal with write access to the alerts table. The collector
# invokes it asynchronously; a payload that fails the contract is logged and
# dropped, a payload that fails to store is retried twice and then parked in
# the dead-letter queue, where an alarm notices it.
# ---------------------------------------------------------------------------

data "archive_file" "writer" {
  type        = "zip"
  output_path = "${path.module}/.build/writer.zip"

  source {
    content  = file("${path.module}/lambda/writer/handler.py")
    filename = "handler.py"
  }

  source {
    content  = file("${path.module}/lambda/common/obs_common.py")
    filename = "obs_common.py"
  }
}

resource "aws_cloudwatch_log_group" "writer" {
  name              = "/aws/lambda/${local.name}-writer"
  retention_in_days = local.log_retention_days
  kms_key_id        = aws_kms_key.this.arn

  tags = local.common_tags
}

resource "aws_sqs_queue" "writer_dlq" {
  name                      = "${local.name}-writer-dlq"
  message_retention_seconds = 1209600
  sqs_managed_sse_enabled   = true

  tags = merge(local.common_tags, { Name = "${local.name}-writer-dlq" })
}

data "aws_iam_policy_document" "writer" {
  source_policy_documents = [data.aws_iam_policy_document.table_encryption.json]

  statement {
    sid       = "OwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.writer.arn}:*"]
  }

  statement {
    sid       = "StoreAlerts"
    actions   = ["dynamodb:PutItem", "dynamodb:UpdateItem"]
    resources = [aws_dynamodb_table.alerts.arn]
  }

  statement {
    sid       = "DeadLetter"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.writer_dlq.arn]
  }
}

resource "aws_iam_role" "writer" {
  name               = "${local.name}-writer"
  description        = "Execution role of the alert writer: validate findings and store them."
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json

  tags = local.common_tags
}

resource "aws_iam_role_policy" "writer" {
  name   = "store-alerts"
  role   = aws_iam_role.writer.id
  policy = data.aws_iam_policy_document.writer.json
}

resource "aws_lambda_function" "writer" {
  function_name = "${local.name}-writer"
  description   = "UrbaniAlertWriterFn: validates a finding against the UrbaniIncidentAlert contract, keeps only grounded evidence, and stores it."
  role          = aws_iam_role.writer.arn

  runtime       = "python3.13"
  architectures = ["arm64"]
  handler       = "handler.lambda_handler"

  filename         = data.archive_file.writer.output_path
  source_code_hash = data.archive_file.writer.output_base64sha256

  timeout     = 30
  memory_size = 256

  environment {
    variables = {
      TABLE_NAME       = aws_dynamodb_table.alerts.name
      ALERT_TTL_DAYS   = tostring(var.alert_ttl_days)
      METRIC_NAMESPACE = local.metric_namespace
    }
  }

  tags = merge(local.common_tags, { Name = "${local.name}-writer", proposal = "UrbaniAlertWriterFn" })

  depends_on = [aws_cloudwatch_log_group.writer, aws_iam_role_policy.writer]
}

resource "aws_lambda_function_event_invoke_config" "writer" {
  function_name                = aws_lambda_function.writer.function_name
  maximum_retry_attempts       = 2
  maximum_event_age_in_seconds = 600

  destination_config {
    on_failure {
      destination = aws_sqs_queue.writer_dlq.arn
    }
  }
}
