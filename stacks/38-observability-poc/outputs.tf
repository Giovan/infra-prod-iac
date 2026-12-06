output "observability" {
  description = "The pipeline, by proposal step."
  value = {
    collector_function = aws_lambda_function.collector.function_name
    writer_function    = aws_lambda_function.writer.function_name
    api_function       = aws_lambda_function.api.function_name
    schedule           = { name = aws_scheduler_schedule.collector.name, expression = var.collector_schedule, enabled = var.collector_enabled }
    log_groups         = { prefix = local.log_group_prefix, suffix = var.log_group_suffix, explicit = var.log_groups }
    alerts_table       = { name = aws_dynamodb_table.alerts.name, gsi = "anomaly_type-index", ttl_days = var.alert_ttl_days }
    guardrail          = { id = aws_bedrock_guardrail.this.guardrail_id, version = aws_bedrock_guardrail_version.this.version, name = var.guardrail_name }
    models             = { primary = var.model_id, fallback = var.fallback_model_id, calls_per_run = var.max_model_calls_per_run, calls_per_day = var.max_model_calls_per_day }
    kms_key_arn        = aws_kms_key.this.arn
    metric_namespace   = local.metric_namespace
    writer_dlq         = aws_sqs_queue.writer_dlq.name
    budget             = try(aws_budgets_budget.poc[0].name, null)
  }
}

output "dashboard" {
  description = "What the custom dashboard needs: the API, its key id, and the IAM policy for a dashboard that runs inside the account."
  value = {
    api_base_url = aws_api_gateway_stage.this.invoke_url
    endpoints = {
      logs     = "${aws_api_gateway_stage.this.invoke_url}/logs/latest?minutes=5"
      alerts   = "${aws_api_gateway_stage.this.invoke_url}/alerts/latest?hours=24"
      services = "${aws_api_gateway_stage.this.invoke_url}/services"
    }
    api_key_header      = "x-api-key"
    api_key_id          = aws_api_gateway_api_key.dashboard.id
    readonly_policy_arn = aws_iam_policy.dashboard.arn
  }
}

output "commands" {
  description = "Ready to paste."
  value = {
    run_collector_now = "aws lambda invoke --region ${local.region} --function-name ${aws_lambda_function.collector.function_name} --cli-binary-format raw-in-base64-out --payload '{\"source\":\"manual\"}' /dev/stdout"
    tail_collector    = "aws logs tail --region ${local.region} ${aws_cloudwatch_log_group.collector.name} --since 1h --format short"
    tail_writer       = "aws logs tail --region ${local.region} ${aws_cloudwatch_log_group.writer.name} --since 1h --format short"
    last_alerts       = "aws dynamodb scan --region ${local.region} --table-name ${aws_dynamodb_table.alerts.name} --max-items 5 --query 'Items[].{service:service_id.S,at:timestamp.S,type:anomaly_type.S,severity:severity.S,summary:summary.S}' --output table"
    get_api_key       = "aws apigateway get-api-key --region ${local.region} --api-key ${aws_api_gateway_api_key.dashboard.id} --include-value --query value --output text"
    curl_logs         = "curl -sS -H \"x-api-key: $(aws apigateway get-api-key --region ${local.region} --api-key ${aws_api_gateway_api_key.dashboard.id} --include-value --query value --output text)\" \"${aws_api_gateway_stage.this.invoke_url}/logs/latest?minutes=15&limit=20\" | jq ."
    curl_alerts       = "curl -sS -H \"x-api-key: $(aws apigateway get-api-key --region ${local.region} --api-key ${aws_api_gateway_api_key.dashboard.id} --include-value --query value --output text)\" \"${aws_api_gateway_stage.this.invoke_url}/alerts/latest?hours=24\" | jq ."
    pause_loop        = "aws scheduler update-schedule --region ${local.region} --name ${aws_scheduler_schedule.collector.name} --schedule-expression '${var.collector_schedule}' --flexible-time-window Mode=OFF --target '{\"Arn\":\"${aws_lambda_function.collector.arn}\",\"RoleArn\":\"${aws_iam_role.scheduler.arn}\"}' --state DISABLED   # or collector_enabled = false and apply"
    model_access      = "aws bedrock get-foundation-model-availability --region ${local.region} --model-id ${local.foundation_model_ids[0]}"
    model_calls_today = "aws cloudwatch get-metric-statistics --region ${local.region} --namespace ${local.metric_namespace} --metric-name ModelCalls --dimensions Name=Function,Value=collector --start-time $(date -u +%Y-%m-%dT00:00:00Z) --end-time $(date -u +%Y-%m-%dT%H:%M:%SZ) --period 86400 --statistics Sum"
  }
}

output "prerequisites" {
  description = "What only a person can do."
  value = [
    "Bedrock model access for Anthropic: console > Bedrock > Model access > Modify > Anthropic > submit the use-case form once. Until then the collector falls back to ${coalesce(var.fallback_model_id, "nothing")}.",
    "The dashboard image: deploy it through stacks/30-app with extra_task_policy_arns = [\"${aws_iam_policy.dashboard.arn}\"] and the API key from `make obs-output`.",
  ]
}
