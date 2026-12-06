output "arn" {
  description = "Load balancer ARN."
  value       = aws_lb.this.arn
}

output "arn_suffix" {
  description = "ARN suffix, used to build CloudWatch dimensions and autoscaling resource labels."
  value       = aws_lb.this.arn_suffix
}

output "dns_name" {
  description = "Public DNS name of the load balancer."
  value       = aws_lb.this.dns_name
}

output "zone_id" {
  description = "Hosted zone id for an alias record pointing at the load balancer."
  value       = aws_lb.this.zone_id
}

output "target_group_arn" {
  description = "Target group every ECS task registers into."
  value       = aws_lb_target_group.this.arn
}

output "target_group_arn_suffix" {
  description = "Target group ARN suffix for request-count-per-target autoscaling."
  value       = aws_lb_target_group.this.arn_suffix
}

output "security_group_id" {
  description = "Load balancer security group. Referenced by the ECS service as its only allowed source."
  value       = aws_security_group.this.id
}

output "http_listener_arn" {
  description = "The port 80 listener. When a certificate is set this only redirects, so app listener rules belong on the HTTPS one."
  value       = aws_lb_listener.http.arn
}

output "https_listener_arn" {
  description = "The port 443 listener, or null when no certificate is set. This is where app stacks attach host-based rules once TLS exists."
  value       = try(one(aws_lb_listener.https).arn, null)
}

output "listener_arns" {
  description = "Listener ARNs, so callers can force ordering before registering targets."
  value       = compact(concat([aws_lb_listener.http.arn], aws_lb_listener.https[*].arn))
}

output "url" {
  description = "Convenience URL for the load balancer."
  value       = "${local.https ? "https" : "http"}://${aws_lb.this.dns_name}"
}
