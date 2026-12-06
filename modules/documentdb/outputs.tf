output "security_group_id" {
  description = "Cluster security group. The workload stack attaches ingress rules to it."
  value       = aws_security_group.this.id
}

output "port" {
  description = "Port clients connect on."
  value       = var.port
}

output "cluster_identifier" {
  description = "Cluster identifier, and the CloudWatch DBClusterIdentifier dimension."
  value       = aws_docdb_cluster.this.cluster_identifier
}

output "arn" {
  description = "Cluster ARN."
  value       = aws_docdb_cluster.this.arn
}

output "endpoint" {
  description = "Writer endpoint. Point the driver here; it discovers the replicas itself."
  value       = aws_docdb_cluster.this.endpoint
}

output "reader_endpoint" {
  description = "Load-balanced reader endpoint, for traffic that can tolerate replica lag."
  value       = aws_docdb_cluster.this.reader_endpoint
}

output "master_username" {
  description = "Master user name."
  value       = aws_docdb_cluster.this.master_username
}

output "secret_arn" {
  description = "Secrets Manager ARN holding the master credential. The password itself stays there."
  value       = aws_docdb_cluster.this.master_user_secret[0].secret_arn
}

output "instance_identifiers" {
  description = "Instance identifiers, and the CloudWatch DBInstanceIdentifier dimensions."
  value       = aws_docdb_cluster_instance.this[*].identifier
}

output "instance_count" {
  description = "Instances in the cluster. Known before apply, so it can size alarms."
  value       = var.instance_count
}

output "instance_class" {
  description = "Instance class in use, so alarm thresholds can be sized against it."
  value       = var.instance_class
}

output "is_serverless" {
  description = "Whether the cluster runs on Serverless v2 capacity units."
  value       = var.instance_class == "db.serverless"
}
