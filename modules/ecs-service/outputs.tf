output "cluster_name" {
  description = "ECS cluster name."
  value       = aws_ecs_cluster.this.name
}

output "cluster_arn" {
  description = "ECS cluster ARN."
  value       = aws_ecs_cluster.this.arn
}

output "service_name" {
  description = "ECS service name."
  value       = aws_ecs_service.this.name
}

output "task_definition_arn" {
  description = "Active task definition revision."
  value       = aws_ecs_task_definition.this.arn
}

output "security_group_id" {
  description = "Security group the task ENIs use. Databases grant ingress to this id."
  value       = aws_security_group.service.id
}

output "task_role_arn" {
  description = "IAM role the application code assumes."
  value       = aws_iam_role.task.arn
}

output "execution_role_arn" {
  description = "IAM role used to pull images and resolve secrets."
  value       = aws_iam_role.execution.arn
}

output "log_group_name" {
  description = "CloudWatch log group receiving container output."
  value       = aws_cloudwatch_log_group.app.name
}

output "internal_url" {
  description = "What another app in the same Service Connect namespace calls this one by, or null outside one."
  value = (local.service_connect
    ? "http://${var.service_connect.discovery_name}${var.service_connect.client_port == 80 ? "" : ":${var.service_connect.client_port}"}"
  : null)
}

output "task_role_name" {
  description = "Task role name, for attaching further policies from the calling stack."
  value       = aws_iam_role.task.name
}

output "compute_mode" {
  description = "Whether the tasks run on fargate or ec2."
  value       = var.compute_mode
}

output "capacity_provider_name" {
  description = "EC2 capacity provider name, or null on Fargate."
  value       = try(one(aws_ecs_capacity_provider.ec2).name, null)
}

output "autoscaling_group_name" {
  description = "Container instance autoscaling group, or null on Fargate."
  value       = try(one(aws_autoscaling_group.this).name, null)
}

output "instance_security_group_id" {
  description = "Container instance security group, or null on Fargate."
  value       = try(one(aws_security_group.instance).id, null)
}
