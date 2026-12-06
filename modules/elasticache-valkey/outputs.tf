output "security_group_id" {
  description = "Cache security group. The workload stack attaches ingress rules to it."
  value       = aws_security_group.this.id
}

output "port" {
  description = "Cache port."
  value       = var.port
}

output "endpoint" {
  description = <<-EOT
    Address clients connect to.

    ElastiCache only gives a replication group a configuration endpoint when
    cluster mode is actually enabled, which takes a cluster-mode parameter
    group — num_node_groups = 1 on its own produces a plain primary/replica
    group whose configuration_endpoint_address is null. Reading only that
    attribute therefore published a null endpoint for every single-shard
    deployment, and every app given enable_cache_access inherited it as an
    empty REDIS_ENDPOINT. Prefer the configuration endpoint when it exists and
    fall back to the primary.
  EOT
  value = try(
    coalesce(
      aws_elasticache_replication_group.this.configuration_endpoint_address,
      aws_elasticache_replication_group.this.primary_endpoint_address,
    ),
    null,
  )
}

output "arn" {
  description = "Replication group ARN."
  value       = aws_elasticache_replication_group.this.arn
}

output "replication_group_id" {
  description = "Replication group id."
  value       = aws_elasticache_replication_group.this.id
}

output "iam_user_name" {
  description = <<-EOT
    Valkey user the application authenticates as, or null when IAM auth is off.
    This is the environment-scoped name rather than the bare iam_user_name
    variable: IAM auth requires the user id and name to match, and ids are
    unique per account and region. The signed token is issued against this
    exact string, so the client has to use it verbatim.
  EOT
  value       = one(aws_elasticache_user.app[*].user_name)
}

output "client_policy_arn" {
  description = "Policy granting elasticache:Connect. Attach it to the task role."
  value       = try(one(aws_iam_policy.client).arn, null)
}

output "shards" {
  description = "Current shard count. Raising it reshards online."
  value       = var.num_node_groups
}

output "member_clusters" {
  description = <<-EOT
    Individual cache clusters inside the replication group. CloudWatch emits the
    memory, CPU and eviction metrics against these ids, not against the group.
  EOT
  value       = sort(tolist(aws_elasticache_replication_group.this.member_clusters))
}

output "node_type" {
  description = "Node type in use, so alarm thresholds can be sized against it."
  value       = var.node_type
}

# The two facts below are derived from the input variables rather than from the
# replication group, so they are known at plan time. Alarm counts depend on
# them: member_clusters is assigned by ElastiCache at create time and cannot
# size a for_each.
output "node_count" {
  description = "Total cache nodes: one per shard plus its replicas. Known before apply."
  value       = var.num_node_groups * (1 + var.replicas_per_node_group)
}

output "has_replicas" {
  description = "Whether any shard has a replica, and therefore whether replication lag is a metric that exists."
  value       = var.replicas_per_node_group > 0
}
