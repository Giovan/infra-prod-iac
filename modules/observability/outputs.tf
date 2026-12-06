output "topic_arn" {
  description = "Topic every alarm, budget threshold and cost anomaly publishes to. Point a pager or a Chatbot channel at this."
  value       = local.topic_arn
}

output "topic_name" {
  description = "Alert topic name."
  value       = try(one(aws_sns_topic.alerts).name, null)
}

output "pending_email_confirmations" {
  description = "Addresses that will receive nothing until somebody clicks the confirmation link AWS sent them."
  value       = var.create_topic ? var.alert_emails : []
}

output "dashboard_name" {
  description = "CloudWatch dashboard name."
  value       = try(one(aws_cloudwatch_dashboard.this).dashboard_name, null)
}

output "dashboard_url" {
  description = "Direct link to the dashboard."
  value = try(
    "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${one(aws_cloudwatch_dashboard.this).dashboard_name}",
    null,
  )
}

output "budget_name" {
  description = "Monthly cost budget, or null when cost guardrails are off for this environment."
  value       = try(one(aws_budgets_budget.monthly).name, null)
}

output "cost_anomaly_monitor_arn" {
  description = "Cost anomaly monitor, or null when it is off."
  value       = try(one(aws_ce_anomaly_monitor.service).arn, null)
}

output "budget_brake_policy_arn" {
  description = "Deny policy the budget action attaches when spend crosses the threshold, or null when the action is off."
  value       = try(one(aws_iam_policy.budget_deny).arn, null)
}

locals {
  # for_each and count alarms mix here, so every entry is iterated the same way:
  # a `for` over a counted resource yields zero or one element without needing
  # an index that may not exist.
  all_alarm_names = sort(compact(concat(
    [for a in aws_cloudwatch_metric_alarm.alb_5xx : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.alb_target_5xx : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.alb_latency : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.alb_unhealthy_hosts : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.alb_no_healthy_hosts : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.ecs_cpu : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.ecs_memory : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.ecs_running_tasks_low : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.ecs_at_ceiling : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.asg_at_ceiling : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.rds_cpu : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.rds_storage : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.rds_memory : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.rds_connections : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.rds_cpu_credits : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.docdb_cpu : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.docdb_connections : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.docdb_memory : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.docdb_cache_hit : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.docdb_cpu_credits : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.docdb_replica_lag : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.cache_cpu : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.cache_memory : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.cache_evictions : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.cache_replication_lag : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.kafka_disk : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.kafka_cpu : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.kafka_offline_partitions : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.kafka_under_replicated : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.nat_bytes : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.nat_port_allocation : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.bastion_health : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.app_errors : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.session_sudo : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.flow_rejects : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.estimated_charges : a.alarm_name],
  )))
}

output "alarm_names" {
  description = "Every alarm this module created, so a smoke test can assert the set rather than eyeball the console."
  value       = local.all_alarm_names
}

output "alarm_count" {
  description = "How many alarms are watching this environment."
  value       = length(local.all_alarm_names)
}
