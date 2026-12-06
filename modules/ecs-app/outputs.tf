output "cluster_name" {
  description = "ECS cluster for this app. Pass it to `aws ecs execute-command --cluster`."
  value       = module.service.cluster_name
}

output "service_name" {
  description = "ECS service name."
  value       = module.service.service_name
}

output "task_definition_arn" {
  description = "Active task definition revision."
  value       = module.service.task_definition_arn
}

output "log_group_name" {
  description = "CloudWatch log group receiving container output."
  value       = module.service.log_group_name
}

output "security_group_id" {
  description = "Security group the task ENIs use. This is the id named in every data-tier rule this app created."
  value       = module.service.security_group_id
}

output "task_role_arn" {
  description = "Role the application code runs as. Attach further permissions to this, not to the execution role."
  value       = module.service.task_role_arn
}

output "execution_role_arn" {
  description = "Role that pulls the image and resolves secrets at task start."
  value       = module.service.execution_role_arn
}

output "target_group_arn" {
  description = "Target group tasks register into."
  value       = aws_lb_target_group.this.arn
}

output "listener_rule_arn" {
  description = "Host rule sending traffic here."
  value       = aws_lb_listener_rule.this.arn
}

output "urls" {
  description = "Where this app answers, once DNS points these names at the shared load balancer."
  value       = [for h in var.host_headers : "https://${h}"]
}

output "alarm_names" {
  description = "Alarms watching this app."
  value = [
    aws_cloudwatch_metric_alarm.cpu.alarm_name,
    aws_cloudwatch_metric_alarm.memory.alarm_name,
    aws_cloudwatch_metric_alarm.task_count.alarm_name,
    aws_cloudwatch_metric_alarm.unhealthy_hosts.alarm_name,
    aws_cloudwatch_metric_alarm.target_5xx.alarm_name,
  ]
}

output "deploy_command" {
  description = "Roll the service onto a freshly pushed image with the same tag."
  value       = "aws ecs update-service --cluster ${module.service.cluster_name} --service ${module.service.service_name} --force-new-deployment --region ${var.region}"
}

output "logs_command" {
  description = "Follow this app's container output."
  value       = "aws logs tail ${module.service.log_group_name} --follow --region ${var.region}"
}

output "exec_command" {
  description = "Open an encrypted, audited shell in a running task."
  value       = "aws ecs execute-command --cluster ${module.service.cluster_name} --task <task-id> --container ${var.app} --interactive --command /bin/sh --region ${var.region}"
}

output "deploy_role_arn" {
  description = "Role GitHub Actions assumes to deploy this app, or null when github_repository is unset."
  value       = try(aws_iam_role.deploy[0].arn, null)
}

output "github" {
  description = "Everything the repository needs: the role, the subjects it is trusted for, a workflow to commit, and the subject-template command when the organization id is enforced."
  value = local.deploy_enabled ? {
    role_arn        = aws_iam_role.deploy[0].arn
    repository      = local.deploy_repository
    subjects        = local.deploy_subjects
    workflow        = local.github_workflow
    subject_command = local.github_subject_command
  } : null
}

output "internal_url" {
  description = "What another app on the platform calls this one by over Service Connect, or null when it has not joined."
  value       = module.service.internal_url
}
