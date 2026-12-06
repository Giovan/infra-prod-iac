output "instance_id" {
  description = "Instance id. Pass it to `aws ssm start-session --target`."
  value       = aws_instance.this.id
}

output "private_ip" {
  description = "Private address of the bastion."
  value       = aws_instance.this.private_ip
}

output "security_group_id" {
  description = "Bastion security group. Databases grant ingress to this id."
  value       = aws_security_group.this.id
}

output "role_arn" {
  description = "Instance role, for scoping who may manage the bastion."
  value       = aws_iam_role.this.arn
}

output "session_log_group_name" {
  description = "Log group prepared for Session Manager session logging."
  value       = aws_cloudwatch_log_group.sessions.name
}

output "session_document_name" {
  description = "Session document that streams a transcript to CloudWatch. Pass it as --document-name."
  value       = aws_ssm_document.session.name
}

output "port_forward_document_names" {
  description = "Per-target port forwarding documents, keyed by label. The remote host is fixed inside each one."
  value       = { for k, doc in aws_ssm_document.port_forward : k => doc.name }
}

output "operator_policy_arn" {
  description = "Policy granting humans a logged session on this bastion. Attach it to the role your team assumes."
  value       = try(one(aws_iam_policy.operator).arn, null)
}

output "operator_policy_name" {
  description = "Name of that policy, which is how an Identity Center permission set references it."
  value       = try(one(aws_iam_policy.operator).name, null)
}

output "instance_arn" {
  description = "Instance ARN, for scoping further policies at it."
  value       = aws_instance.this.arn
}

output "patch_association_id" {
  description = "Patch Manager association keeping the box current, or null when patching is off."
  value       = try(one(aws_ssm_association.patch).association_id, null)
}
