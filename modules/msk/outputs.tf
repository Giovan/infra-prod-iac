output "security_group_id" {
  description = "Broker security group. The workload stack attaches ingress rules to it."
  value       = aws_security_group.this.id
}

output "arn" {
  description = "Cluster ARN."
  value       = aws_msk_cluster.this.arn
}

output "cluster_name" {
  description = "Cluster name."
  value       = aws_msk_cluster.this.cluster_name
}

output "bootstrap_brokers" {
  description = "Bootstrap servers for SASL/IAM over TLS, on port 9098."
  value       = aws_msk_cluster.this.bootstrap_brokers_sasl_iam
}

output "zookeeper_connect_string" {
  description = "ZooKeeper endpoints. Admin tooling only; clients never need this."
  value       = aws_msk_cluster.this.zookeeper_connect_string
}

output "broker_count" {
  description = "Number of brokers in the cluster."
  value       = local.broker_count
}

output "replication_factor" {
  description = "Default topic replication factor."
  value       = local.replication_factor
}

output "min_insync_replicas" {
  description = "Replicas that must acknowledge a write before it is considered committed."
  value       = local.min_insync
}

output "client_policy_arn" {
  description = "Policy granting produce and consume rights. Attach it to the task role."
  value       = aws_iam_policy.client.arn
}

output "client_port" {
  description = "Port SASL/IAM clients connect on."
  value       = 9098
}

output "broker_volume_size" {
  description = "EBS storage per broker in GiB, for sizing disk-usage alarms."
  value       = var.broker_volume_size
}
