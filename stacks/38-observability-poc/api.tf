# ---------------------------------------------------------------------------
# Read-only API (proposal step 9's "API Gateway · LIVE logs · x-api-key")
#
# One REST API, one Lambda, GET only, every route behind an API key and a
# usage plan that throttles and caps the month. Routes:
#
#   GET /logs/latest?minutes=5&service=auth&filter=error&limit=200
#   GET /alerts/latest?hours=24&service=auth&anomaly_type=UPSTREAM_TIMEOUT
#   GET /services
#
# Every answer carries "provenance": "live", which is what the dashboard
# shows next to a value so nobody mistakes a placeholder for telemetry.
#
# The key's value is held by API Gateway. `make obs-output` prints the
# command that reads it; Terraform state also holds it, like any API key.
# ---------------------------------------------------------------------------

data "archive_file" "api" {
  type        = "zip"
  output_path = "${path.module}/.build/api.zip"

  source {
    content  = file("${path.module}/lambda/api/handler.py")
    filename = "handler.py"
  }

  source {
    content  = file("${path.module}/lambda/common/obs_common.py")
    filename = "obs_common.py"
  }
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/lambda/${local.name}-api"
  retention_in_days = local.log_retention_days
  kms_key_id        = aws_kms_key.this.arn

  tags = local.common_tags
}

data "aws_iam_policy_document" "api" {
  source_policy_documents = [data.aws_iam_policy_document.table_encryption.json]

  statement {
    sid       = "OwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.api.arn}:*"]
  }

  statement {
    sid       = "DiscoverLogGroups"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["*"]
  }

  statement {
    sid       = "ReadApplicationLogs"
    actions   = ["logs:FilterLogEvents", "logs:DescribeLogStreams"]
    resources = concat(local.log_group_arns, local.log_group_stream_arns)
  }

  statement {
    sid       = "ReadAlerts"
    actions   = ["dynamodb:Query", "dynamodb:Scan"]
    resources = [aws_dynamodb_table.alerts.arn, "${aws_dynamodb_table.alerts.arn}/index/*"]
  }
}

resource "aws_iam_role" "api" {
  name               = "${local.name}-api"
  description        = "Execution role of the read-only API: filter logs, read alerts."
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json

  tags = local.common_tags
}

resource "aws_iam_role_policy" "api" {
  name   = "read-logs-and-alerts"
  role   = aws_iam_role.api.id
  policy = data.aws_iam_policy_document.api.json
}

resource "aws_lambda_function" "api" {
  function_name = "${local.name}-api"
  description   = "Read-only API for the observability dashboard: live logs, stored alerts, watched services."
  role          = aws_iam_role.api.arn

  runtime       = "python3.13"
  architectures = ["arm64"]
  handler       = "handler.lambda_handler"

  filename         = data.archive_file.api.output_path
  source_code_hash = data.archive_file.api.output_base64sha256

  # API Gateway gives an integration 29 seconds; stay under it.
  timeout     = 25
  memory_size = 512

  environment {
    variables = {
      LOG_GROUP_PREFIX    = local.log_group_prefix
      LOG_GROUP_SUFFIX    = var.log_group_suffix
      LOG_GROUPS          = join(",", var.log_groups)
      TABLE_NAME          = aws_dynamodb_table.alerts.name
      DEFAULT_MINUTES     = tostring(var.window_minutes)
      MAX_MINUTES         = tostring(var.api_max_window_minutes)
      MAX_EVENTS          = tostring(var.api_max_events)
      MAX_PAGES_PER_GROUP = "5"
      MAX_ALERT_HOURS     = "720"
      METRIC_NAMESPACE    = local.metric_namespace
    }
  }

  tags = merge(local.common_tags, { Name = "${local.name}-api" })

  depends_on = [aws_cloudwatch_log_group.api, aws_iam_role_policy.api]
}

resource "aws_lambda_permission" "api" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.this.execution_arn}/*/GET/*"
}

# ---------------------------------------------------------------------------
# API Gateway
# ---------------------------------------------------------------------------

resource "aws_api_gateway_rest_api" "this" {
  name        = "${local.name}-api"
  description = "Read-only live logs, alerts and services for the observability dashboard. x-api-key required."

  endpoint_configuration {
    types = ["REGIONAL"]
  }

  tags = merge(local.common_tags, { Name = "${local.name}-api" })
}

resource "aws_api_gateway_resource" "proxy" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  parent_id   = aws_api_gateway_rest_api.this.root_resource_id
  path_part   = "{proxy+}"
}

resource "aws_api_gateway_method" "proxy" {
  rest_api_id      = aws_api_gateway_rest_api.this.id
  resource_id      = aws_api_gateway_resource.proxy.id
  http_method      = "GET"
  authorization    = "NONE"
  api_key_required = true

  request_parameters = {
    "method.request.path.proxy" = true
  }
}

resource "aws_api_gateway_integration" "proxy" {
  rest_api_id             = aws_api_gateway_rest_api.this.id
  resource_id             = aws_api_gateway_resource.proxy.id
  http_method             = aws_api_gateway_method.proxy.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api.invoke_arn
}

resource "aws_api_gateway_deployment" "this" {
  rest_api_id = aws_api_gateway_rest_api.this.id

  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.proxy.path_part,
      aws_api_gateway_method.proxy.http_method,
      aws_api_gateway_method.proxy.api_key_required,
      aws_api_gateway_integration.proxy.type,
      aws_api_gateway_integration.proxy.uri,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [aws_api_gateway_integration.proxy]
}

resource "aws_api_gateway_stage" "this" {
  rest_api_id   = aws_api_gateway_rest_api.this.id
  deployment_id = aws_api_gateway_deployment.this.id
  stage_name    = var.api_stage_name
  description   = "Read-only dashboard API"

  tags = local.common_tags
}

resource "aws_api_gateway_method_settings" "all" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  stage_name  = aws_api_gateway_stage.this.stage_name
  method_path = "*/*"

  settings {
    metrics_enabled        = true
    throttling_rate_limit  = var.api_rate_limit
    throttling_burst_limit = var.api_burst_limit
  }
}

resource "aws_api_gateway_api_key" "dashboard" {
  name        = "${local.name}-dashboard"
  description = "The dashboard's key to the read-only API. Rotate by tainting this resource."
  enabled     = true

  tags = local.common_tags
}

resource "aws_api_gateway_usage_plan" "dashboard" {
  name        = "${local.name}-dashboard"
  description = "Throttle and monthly cap for the dashboard key."

  api_stages {
    api_id = aws_api_gateway_rest_api.this.id
    stage  = aws_api_gateway_stage.this.stage_name
  }

  throttle_settings {
    rate_limit  = var.api_rate_limit
    burst_limit = var.api_burst_limit
  }

  quota_settings {
    limit  = var.api_monthly_quota
    period = "MONTH"
  }

  tags = local.common_tags
}

resource "aws_api_gateway_usage_plan_key" "dashboard" {
  key_id        = aws_api_gateway_api_key.dashboard.id
  key_type      = "API_KEY"
  usage_plan_id = aws_api_gateway_usage_plan.dashboard.id
}
