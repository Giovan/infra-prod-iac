output "cluster_identifier" {
  description = "Aurora cluster identifier."
  value       = aws_rds_cluster.this.cluster_identifier
}

output "cluster_arn" {
  description = "Aurora cluster ARN."
  value       = aws_rds_cluster.this.arn
}

output "cluster_endpoint" {
  description = "Writer endpoint. All writes and consistent reads go here."
  value       = aws_rds_cluster.this.endpoint
}

output "reader_endpoint" {
  description = "Reader endpoint. Load-balanced across readers; use for read-only workloads."
  value       = aws_rds_cluster.this.reader_endpoint
}

output "port" {
  description = "Postgres port."
  value       = aws_rds_cluster.this.port
}

output "database_name" {
  description = "Default database name."
  value       = aws_rds_cluster.this.database_name
}

output "master_username" {
  description = "Master username."
  value       = aws_rds_cluster.this.master_username
}

output "secret_arn" {
  description = "Secrets Manager ARN holding the master credential."
  value       = aws_rds_cluster.this.master_user_secret[0].secret_arn
}

output "security_group_id" {
  description = "Shared cluster security group. The workload stack attaches ingress rules to it."
  value       = aws_security_group.this.id
}

output "instances" {
  description = "Per-instance details."
  value = {
    for k, inst in aws_rds_cluster_instance.this : k => {
      identifier     = inst.identifier
      arn            = inst.arn
      endpoint       = inst.endpoint
      instance_class = inst.instance_class
      promotion_tier = inst.promotion_tier
      writer         = inst.writer
    }
  }
}
