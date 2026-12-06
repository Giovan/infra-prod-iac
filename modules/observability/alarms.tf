# ---------------------------------------------------------------------------
# Service alarms
#
# Grouped by tier, and every one of them is either "a user is having a bad
# time" or "this will cost money or fall over soon". Nothing alarms on a metric
# nobody would act on.
#
# treat_missing_data is chosen per alarm rather than left at the default:
# "missing" for things that legitimately go quiet (a dev account at night),
# "breaching" for things whose absence is itself the failure.
# ---------------------------------------------------------------------------

locals {
  period = 300

  # RunningTaskCount is a Container Insights metric. With Insights off, the
  # target group's HealthyHostCount stands in for it (the ecs-app module says
  # why that is a fair swap for a load-balanced service), which needs var.alb;
  # with neither there is nothing to count and both alarms are skipped.
  ecs_count = var.ecs == null ? null : (
    var.ecs.container_insights ? {
      namespace   = "ECS/ContainerInsights"
      metric_name = "RunningTaskCount"
      dimensions  = tomap({ ClusterName = var.ecs.cluster_name, ServiceName = var.ecs.service_name })
      } : var.alb == null ? null : {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HealthyHostCount"
      dimensions  = tomap({ LoadBalancer = var.alb.arn_suffix, TargetGroup = var.alb.target_group_arn_suffix })
    }
  )

  # t-class Postgres runs on CPU credits. Exhausting them does not degrade
  # gracefully, and the CPUUtilization alarm will not see it coming because a
  # throttled instance looks idle.
  burstable_databases = {
    for k, db in var.databases : k => db
    if can(regex("^db\\.t[0-9]", db.instance_class))
  }

  # for_each keys have to be known at plan time, and several of the ids these
  # alarms point at are not: ElastiCache names its member clusters when the
  # group is created, and a NAT gateway id exists only once it does. So the
  # alarms are keyed by ordinal, which comes from a variable, and the id is
  # used only in the dimension, where an apply-time value is fine.
  #
  # The ordinals line up because both lists are ordered: member_clusters is
  # sorted by the cache module, and the NAT gateway list follows AZ order.
  cache_nodes = var.cache == null ? {} : {
    for i in range(var.cache.node_count) : tostring(i + 1) => i
  }

  # Broker ids are 1..N, so the key is also the dimension value here.
  kafka_brokers = var.kafka == null ? {} : {
    for i in range(var.kafka.broker_count) : tostring(i + 1) => i
  }

  nat_gateways = {
    for i in range(length(var.nat_gateway_ids)) : tostring(i + 1) => i
  }

  docdb_instances = var.documentdb == null ? {} : {
    for i in range(var.documentdb.instance_count) : tostring(i + 1) => i
  }

  # Serverless capacity has no CPU credits to run out of, and neither do the
  # non-burstable provisioned classes.
  docdb_burstable = var.documentdb != null && can(regex("^db\\.t[0-9]", var.documentdb.instance_class))
}

# ---------------------------------------------------------------------------
# Load balancer
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  count = var.alb != null ? 1 : 0

  alarm_name        = "${var.name}-alb-5xx"
  alarm_description = "The load balancer itself is returning 5xx: no healthy target, or the target is not answering in time. Unlike target 5xx this never reaches the application."

  namespace   = "AWS/ApplicationELB"
  metric_name = "HTTPCode_ELB_5XX_Count"
  statistic   = "Sum"
  dimensions  = { LoadBalancer = var.alb.arn_suffix }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.alb_5xx_count
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "alb_target_5xx" {
  count = var.alb != null ? 1 : 0

  alarm_name        = "${var.name}-target-5xx"
  alarm_description = "The application is returning 5xx. Deploy-shaped if it starts at a rollout, load-shaped if it tracks request count."

  namespace   = "AWS/ApplicationELB"
  metric_name = "HTTPCode_Target_5XX_Count"
  statistic   = "Sum"

  dimensions = {
    LoadBalancer = var.alb.arn_suffix
    TargetGroup  = var.alb.target_group_arn_suffix
  }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.alb_target_5xx_count
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "alb_latency" {
  count = var.alb != null ? 1 : 0

  alarm_name        = "${var.name}-target-latency"
  alarm_description = "Ninetieth percentile response time is above target. p90 rather than Average, because an average hides the tail that users actually notice."

  namespace          = "AWS/ApplicationELB"
  metric_name        = "TargetResponseTime"
  extended_statistic = "p90"

  dimensions = {
    LoadBalancer = var.alb.arn_suffix
    TargetGroup  = var.alb.target_group_arn_suffix
  }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.alb_p90_latency_seconds
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "alb_unhealthy_hosts" {
  count = var.alb != null ? 1 : 0

  alarm_name        = "${var.name}-unhealthy-targets"
  alarm_description = "Tasks are registered but failing the health check. Expected briefly during a deployment, a problem if it persists."

  namespace   = "AWS/ApplicationELB"
  metric_name = "UnHealthyHostCount"
  statistic   = "Maximum"

  dimensions = {
    LoadBalancer = var.alb.arn_suffix
    TargetGroup  = var.alb.target_group_arn_suffix
  }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "alb_no_healthy_hosts" {
  count = var.alb != null ? 1 : 0

  alarm_name        = "${var.name}-no-healthy-targets"
  alarm_description = "Nothing behind the load balancer is serving. This is the outage alarm."

  namespace   = "AWS/ApplicationELB"
  metric_name = "HealthyHostCount"
  statistic   = "Minimum"

  dimensions = {
    LoadBalancer = var.alb.arn_suffix
    TargetGroup  = var.alb.target_group_arn_suffix
  }

  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "LessThanThreshold"

  # A missing HealthyHostCount means the target group has nothing in it at all,
  # which is the condition this alarm exists to catch.
  treat_missing_data = "breaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

# ---------------------------------------------------------------------------
# ECS service
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "ecs_cpu" {
  count = var.ecs != null ? 1 : 0

  alarm_name        = "${var.name}-ecs-cpu"
  alarm_description = "Service CPU is above the autoscaling target for long enough that scaling is not keeping up, or has hit its ceiling."

  namespace   = "AWS/ECS"
  metric_name = "CPUUtilization"
  statistic   = "Average"

  dimensions = {
    ClusterName = var.ecs.cluster_name
    ServiceName = var.ecs.service_name
  }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.ecs_cpu_percent
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "ecs_memory" {
  count = var.ecs != null ? 1 : 0

  alarm_name        = "${var.name}-ecs-memory"
  alarm_description = "Service memory is high. Memory pressure kills tasks outright rather than slowing them down, so this is the more urgent of the two."

  namespace   = "AWS/ECS"
  metric_name = "MemoryUtilization"
  statistic   = "Average"

  dimensions = {
    ClusterName = var.ecs.cluster_name
    ServiceName = var.ecs.service_name
  }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.ecs_memory_percent
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "ecs_running_tasks_low" {
  count = local.ecs_count != null ? 1 : 0

  alarm_name        = "${var.name}-ecs-tasks-below-floor"
  alarm_description = "Fewer ${var.ecs.container_insights ? "tasks are running" : "targets are healthy"} than the autoscaling floor. Either placement is failing or tasks are crash-looping."

  namespace   = local.ecs_count.namespace
  metric_name = local.ecs_count.metric_name
  statistic   = "Minimum"

  dimensions = local.ecs_count.dimensions

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = var.ecs.min_tasks
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

# The cost side of autoscaling. Target tracking will happily sit at max_count
# for a week, and the bill is the only other thing that would tell you.
resource "aws_cloudwatch_metric_alarm" "ecs_at_ceiling" {
  count = local.ecs_count != null ? 1 : 0

  alarm_name        = "${var.name}-ecs-at-autoscaling-ceiling"
  alarm_description = "The service has been pinned at its autoscaling maximum of ${var.ecs.max_tasks} tasks. Either the ceiling is now the constraint on capacity, or something is scaling for the wrong reason and costing money."

  namespace   = local.ecs_count.namespace
  metric_name = local.ecs_count.metric_name
  statistic   = "Minimum"

  dimensions = local.ecs_count.dimensions

  # An hour at the ceiling, not five minutes: a deployment briefly doubles the
  # task count and should not page anyone.
  period              = 900
  evaluation_periods  = 4
  threshold           = var.ecs.max_tasks
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "asg_at_ceiling" {
  count = local.ec2_mode ? 1 : 0

  alarm_name        = "${var.name}-container-fleet-at-max"
  alarm_description = "The container instance fleet has been at its maximum of ${var.ecs.asg_max_size} instances. This is the real ceiling on how far the service can scale, and the largest single lever on compute cost."

  namespace   = "AWS/AutoScaling"
  metric_name = "GroupInServiceInstances"
  statistic   = "Minimum"
  dimensions  = { AutoScalingGroupName = var.ecs.autoscaling_group_name }

  period              = 900
  evaluation_periods  = 4
  threshold           = var.ecs.asg_max_size
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Postgres
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "rds_cpu" {
  for_each = var.databases

  alarm_name        = "${var.name}-${each.key}-db-cpu"
  alarm_description = "Sustained CPU on ${each.value.identifier}."

  namespace   = "AWS/RDS"
  metric_name = "CPUUtilization"
  statistic   = "Average"
  dimensions  = { DBInstanceIdentifier = each.value.identifier }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.rds_cpu_percent
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "rds_storage" {
  for_each = var.databases

  alarm_name        = "${var.name}-${each.key}-db-storage"
  alarm_description = "Free storage on ${each.value.identifier} is under ${local.th.rds_free_storage_percent} percent of the ${each.value.allocated_storage} GiB allocated. Storage autoscaling raises the allocation, which makes this threshold progressively more conservative rather than wrong."

  namespace   = "AWS/RDS"
  metric_name = "FreeStorageSpace"
  statistic   = "Minimum"
  dimensions  = { DBInstanceIdentifier = each.value.identifier }

  period             = local.period
  evaluation_periods = 1

  # Bytes, hence the conversion from the GiB the instance is sized in.
  threshold           = each.value.allocated_storage * (local.th.rds_free_storage_percent / 100) * 1024 * 1024 * 1024
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "rds_memory" {
  for_each = var.databases

  alarm_name        = "${var.name}-${each.key}-db-memory"
  alarm_description = "Freeable memory on ${each.value.identifier} is low. Postgres will start reading from disk what it used to serve from cache."

  namespace   = "AWS/RDS"
  metric_name = "FreeableMemory"
  statistic   = "Minimum"
  dimensions  = { DBInstanceIdentifier = each.value.identifier }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.rds_freeable_memory_mb * 1024 * 1024
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "rds_connections" {
  for_each = var.databases

  alarm_name        = "${var.name}-${each.key}-db-connections"
  alarm_description = "Connection count on ${each.value.identifier} is high. Ten tasks with their own pools is the usual cause; a pooler is the usual fix."

  namespace   = "AWS/RDS"
  metric_name = "DatabaseConnections"
  statistic   = "Maximum"
  dimensions  = { DBInstanceIdentifier = each.value.identifier }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.rds_connections
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "rds_cpu_credits" {
  for_each = local.burstable_databases

  alarm_name        = "${var.name}-${each.key}-db-cpu-credits"
  alarm_description = "${each.value.identifier} is a burstable ${each.value.instance_class} and is running out of CPU credits. Once they are gone the instance is throttled to its baseline and looks idle while queries queue, which is why the CPU alarm will not catch this."

  namespace   = "AWS/RDS"
  metric_name = "CPUCreditBalance"
  statistic   = "Minimum"
  dimensions  = { DBInstanceIdentifier = each.value.identifier }

  period              = local.period
  evaluation_periods  = 1
  threshold           = local.th.rds_cpu_credit_balance
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Valkey
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "cache_cpu" {
  for_each = local.cache_nodes

  alarm_name        = "${var.name}-cache-cpu-node-${each.key}"
  alarm_description = "Engine CPU on cache node ${each.key}. EngineCPUUtilization rather than CPUUtilization: Valkey is single-threaded per shard, so the host-level figure understates saturation on a multi-core node."

  namespace   = "AWS/ElastiCache"
  metric_name = "EngineCPUUtilization"
  statistic   = "Average"
  dimensions  = { CacheClusterId = var.cache.member_clusters[each.value] }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.cache_cpu_percent
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "cache_memory" {
  for_each = local.cache_nodes

  alarm_name        = "${var.name}-cache-memory-node-${each.key}"
  alarm_description = "Memory used on cache node ${each.key} against the node's maxmemory. Past this the eviction policy starts deciding what your cache no longer holds."

  namespace   = "AWS/ElastiCache"
  metric_name = "DatabaseMemoryUsagePercentage"
  statistic   = "Average"
  dimensions  = { CacheClusterId = var.cache.member_clusters[each.value] }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.cache_memory_percent
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "cache_evictions" {
  for_each = local.cache_nodes

  alarm_name        = "${var.name}-cache-evictions-node-${each.key}"
  alarm_description = "Cache node ${each.key} is evicting keys to make room. Add a shard rather than a bigger node: docs/SCALING.md, cache_shards."

  namespace   = "AWS/ElastiCache"
  metric_name = "Evictions"
  statistic   = "Sum"
  dimensions  = { CacheClusterId = var.cache.member_clusters[each.value] }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.cache_evictions
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Kafka
#
# The per-broker metrics below need enhanced_monitoring at PER_BROKER or finer,
# which the msk module defaults to.
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "kafka_disk" {
  for_each = local.kafka_brokers

  alarm_name        = "${var.name}-kafka-disk-broker-${each.key}"
  alarm_description = "Broker ${each.key} has used more than ${local.th.kafka_disk_percent} percent of its ${var.kafka.broker_volume_size} GiB log volume. A full log volume takes the broker offline and it does not come back on its own."

  namespace   = "AWS/Kafka"
  metric_name = "KafkaDataLogsDiskUsed"
  statistic   = "Maximum"

  dimensions = {
    "Cluster Name" = var.kafka.cluster_name
    "Broker ID"    = each.key
  }

  period              = local.period
  evaluation_periods  = 1
  threshold           = local.th.kafka_disk_percent
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "kafka_cpu" {
  for_each = local.kafka_brokers

  alarm_name        = "${var.name}-kafka-cpu-broker-${each.key}"
  alarm_description = "Idle CPU on broker ${each.key} has fallen below ${local.th.kafka_cpu_idle_percent} percent. On the burstable kafka.t3.small this is the point where credits start draining."

  namespace   = "AWS/Kafka"
  metric_name = "CpuIdle"
  statistic   = "Average"

  dimensions = {
    "Cluster Name" = var.kafka.cluster_name
    "Broker ID"    = each.key
  }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.kafka_cpu_idle_percent
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "kafka_offline_partitions" {
  count = var.kafka != null ? 1 : 0

  alarm_name        = "${var.name}-kafka-offline-partitions"
  alarm_description = "Partitions have no leader, so producers and consumers on them are stopped. With unclean.leader.election disabled this stays broken until the in-sync replica returns."

  namespace   = "AWS/Kafka"
  metric_name = "OfflinePartitionsCount"
  statistic   = "Maximum"
  dimensions  = { "Cluster Name" = var.kafka.cluster_name }

  period              = 60
  evaluation_periods  = 3
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "kafka_under_replicated" {
  count = var.kafka != null && var.kafka.broker_count > 1 ? 1 : 0

  alarm_name        = "${var.name}-kafka-under-replicated"
  alarm_description = "Partitions are below their replication factor. Writes still succeed until the count drops under min.insync.replicas, at which point producers block."

  namespace   = "AWS/Kafka"
  metric_name = "UnderReplicatedPartitions"
  statistic   = "Maximum"
  dimensions  = { "Cluster Name" = var.kafka.cluster_name }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

# ---------------------------------------------------------------------------
# NAT gateways
#
# Both a traffic signal and a cost signal: NAT bills per GiB processed, and in
# this stack it is already a larger line than the compute.
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "nat_bytes" {
  for_each = local.nat_gateways

  alarm_name        = "${var.name}-nat-throughput-${each.key}"
  alarm_description = "NAT gateway ${each.key} processed more than ${floor(local.th.nat_bytes_per_hour / 1024 / 1024 / 1024)} GiB in an hour. NAT is billed per GiB, so an unexpected jump here is a bill before it is anything else."

  namespace   = "AWS/NATGateway"
  metric_name = "BytesOutToDestination"
  statistic   = "Sum"
  dimensions  = { NatGatewayId = var.nat_gateway_ids[each.value] }

  period              = 3600
  evaluation_periods  = 1
  threshold           = local.th.nat_bytes_per_hour
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "nat_port_allocation" {
  for_each = local.nat_gateways

  alarm_name        = "${var.name}-nat-port-exhaustion-${each.key}"
  alarm_description = "NAT gateway ${each.key} could not allocate a source port. Outbound connections are being dropped, and the symptom in the application looks like a flaky upstream."

  namespace   = "AWS/NATGateway"
  metric_name = "ErrorPortAllocation"
  statistic   = "Sum"
  dimensions  = { NatGatewayId = var.nat_gateway_ids[each.value] }

  period              = local.period
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Bastion
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "bastion_health" {
  count = var.bastion != null ? 1 : 0

  alarm_name        = "${var.name}-bastion-status-check"
  alarm_description = "The bastion is failing its status checks. Nobody can reach the data tier for maintenance until it is replaced."

  namespace   = "AWS/EC2"
  metric_name = "StatusCheckFailed"
  statistic   = "Maximum"
  dimensions  = { InstanceId = var.bastion.instance_id }

  period              = 60
  evaluation_periods  = 3
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "cache_replication_lag" {
  for_each = var.cache != null && var.cache.has_replicas ? local.cache_nodes : {}

  alarm_name        = "${var.name}-cache-replication-lag-node-${each.key}"
  alarm_description = "Cache node ${each.key} is behind its primary. A failover now would serve whatever the replica had, so this bounds how stale a failover can leave the cache."

  namespace   = "AWS/ElastiCache"
  metric_name = "ReplicationLag"
  statistic   = "Maximum"
  dimensions  = { CacheClusterId = var.cache.member_clusters[each.value] }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = 10
  comparison_operator = "GreaterThanThreshold"

  # Primaries do not report this metric, so absence is normal rather than bad.
  treat_missing_data = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

# ---------------------------------------------------------------------------
# DocumentDB
#
# Instance-level metrics carry DBInstanceIdentifier, replica lag is reported at
# the cluster. Keyed by ordinal for the same reason as the cache: the alarm set
# has to be countable before the cluster exists.
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "docdb_cpu" {
  for_each = local.docdb_instances

  alarm_name        = "${var.name}-docdb-cpu-${each.key}"
  alarm_description = "Sustained CPU on DocumentDB instance ${each.key}."

  namespace   = "AWS/DocDB"
  metric_name = "CPUUtilization"
  statistic   = "Average"
  dimensions  = { DBInstanceIdentifier = var.documentdb.instance_identifiers[each.value] }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.docdb_cpu_percent
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "docdb_connections" {
  for_each = local.docdb_instances

  alarm_name        = "${var.name}-docdb-connections-${each.key}"
  alarm_description = "Connection count on DocumentDB instance ${each.key} is high. The per-instance ceiling scales with instance size, so this moves when the class does."

  namespace   = "AWS/DocDB"
  metric_name = "DatabaseConnections"
  statistic   = "Maximum"
  dimensions  = { DBInstanceIdentifier = var.documentdb.instance_identifiers[each.value] }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.docdb_connections
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "docdb_memory" {
  for_each = local.docdb_instances

  alarm_name        = "${var.name}-docdb-memory-${each.key}"
  alarm_description = "Freeable memory on DocumentDB instance ${each.key} is low. DocumentDB serves the working set from memory, so this is where latency starts climbing."

  namespace   = "AWS/DocDB"
  metric_name = "FreeableMemory"
  statistic   = "Minimum"
  dimensions  = { DBInstanceIdentifier = var.documentdb.instance_identifiers[each.value] }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.docdb_freeable_memory_mb * 1024 * 1024
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

# The leading indicator for the memory alarm above: the buffer cache stops
# absorbing reads before free memory bottoms out, and queries start hitting
# storage while CPU still looks healthy.
resource "aws_cloudwatch_metric_alarm" "docdb_cache_hit" {
  for_each = local.docdb_instances

  alarm_name        = "${var.name}-docdb-cache-hit-ratio-${each.key}"
  alarm_description = "Buffer cache hit ratio on DocumentDB instance ${each.key} has fallen below ${local.th.docdb_cache_hit_percent} percent. Either the working set outgrew memory or a query is scanning instead of using an index."

  namespace   = "AWS/DocDB"
  metric_name = "BufferCacheHitRatio"
  statistic   = "Average"
  dimensions  = { DBInstanceIdentifier = var.documentdb.instance_identifiers[each.value] }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.docdb_cache_hit_percent
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "docdb_cpu_credits" {
  for_each = local.docdb_burstable ? local.docdb_instances : {}

  alarm_name        = "${var.name}-docdb-cpu-credits-${each.key}"
  alarm_description = "DocumentDB instance ${each.key} is a burstable ${var.documentdb.instance_class} and is running out of CPU credits. A throttled instance looks idle, which is why the CPU alarm cannot catch this."

  namespace   = "AWS/DocDB"
  metric_name = "CPUCreditBalance"
  statistic   = "Minimum"
  dimensions  = { DBInstanceIdentifier = var.documentdb.instance_identifiers[each.value] }

  period              = local.period
  evaluation_periods  = 1
  threshold           = local.th.docdb_cpu_credit_balance
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "docdb_replica_lag" {
  count = var.documentdb != null && var.documentdb.has_replicas ? 1 : 0

  alarm_name        = "${var.name}-docdb-replica-lag"
  alarm_description = "A DocumentDB replica is behind the writer. Reads sent to the reader endpoint are this stale, and a failover now would promote an instance missing that much."

  namespace   = "AWS/DocDB"
  metric_name = "DBClusterReplicaLagMaximum"
  statistic   = "Maximum"
  dimensions  = { DBClusterIdentifier = var.documentdb.cluster_identifier }

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.docdb_replica_lag_ms
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}
