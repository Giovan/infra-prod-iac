# ---------------------------------------------------------------------------
# Dashboard
#
# The same metrics the alarms watch, in the order you would read them during an
# incident: what the user sees, then what is serving them, then what they are
# reading from, then what it costs. Widgets for absent services are dropped
# rather than left empty, so the layout closes up in an account without Kafka.
# ---------------------------------------------------------------------------

locals {
  dash_height = 6

  # Each entry is one row of the dashboard. y coordinates are assigned below so
  # that removing a service does not leave a gap.
  dashboard_rows = concat(
    var.alb == null ? [] : [[
      {
        type = "metric"
        properties = {
          title  = "Requests and errors"
          region = var.region
          view   = "timeSeries"
          period = 300
          stat   = "Sum"
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb.arn_suffix, { label = "requests" }],
            [".", "HTTPCode_Target_5XX_Count", ".", ".", { label = "target 5xx", yAxis = "right" }],
            [".", "HTTPCode_ELB_5XX_Count", ".", ".", { label = "elb 5xx", yAxis = "right" }],
          ]
        }
      },
      {
        type = "metric"
        properties = {
          title  = "Latency and healthy targets"
          region = var.region
          view   = "timeSeries"
          period = 300
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb.arn_suffix, "TargetGroup", var.alb.target_group_arn_suffix, { label = "p90", stat = "p90" }],
            ["...", { label = "p99", stat = "p99" }],
            ["AWS/ApplicationELB", "HealthyHostCount", "LoadBalancer", var.alb.arn_suffix, "TargetGroup", var.alb.target_group_arn_suffix, { label = "healthy targets", stat = "Minimum", yAxis = "right" }],
          ]
        }
      },
    ]],

    var.ecs == null ? [] : [[
      {
        type = "metric"
        properties = {
          title  = "Service utilisation"
          region = var.region
          view   = "timeSeries"
          period = 300
          stat   = "Average"
          metrics = [
            ["AWS/ECS", "CPUUtilization", "ClusterName", var.ecs.cluster_name, "ServiceName", var.ecs.service_name, { label = "cpu" }],
            [".", "MemoryUtilization", ".", ".", ".", ".", { label = "memory" }],
          ]
          annotations = {
            horizontal = [
              { label = "cpu alarm", value = local.th.ecs_cpu_percent },
              { label = "memory alarm", value = local.th.ecs_memory_percent },
            ]
          }
        }
      },
      {
        type = "metric"
        properties = {
          title  = "Task count against its bounds"
          region = var.region
          view   = "timeSeries"
          period = 300
          # Insights off: healthy and unhealthy targets in place of running and
          # pending tasks. Same shape, same bounds.
          metrics = var.ecs.container_insights ? [
            ["ECS/ContainerInsights", "RunningTaskCount", "ClusterName", var.ecs.cluster_name, "ServiceName", var.ecs.service_name, { label = "running", stat = "Minimum" }],
            [".", "PendingTaskCount", ".", ".", ".", ".", { label = "pending", stat = "Maximum" }],
            ] : [
            ["AWS/ApplicationELB", "HealthyHostCount", "LoadBalancer", try(var.alb.arn_suffix, ""), "TargetGroup", try(var.alb.target_group_arn_suffix, ""), { label = "healthy", stat = "Minimum" }],
            [".", "UnHealthyHostCount", ".", ".", ".", ".", { label = "unhealthy", stat = "Maximum" }],
          ]
          annotations = {
            horizontal = [
              { label = "floor", value = var.ecs.min_tasks },
              { label = "ceiling", value = var.ecs.max_tasks },
            ]
          }
        }
      },
    ]],

    length(var.databases) == 0 ? [] : [[
      {
        type = "metric"
        properties = {
          title  = "Database CPU and connections"
          region = var.region
          view   = "timeSeries"
          period = 300
          metrics = concat(
            [for k, db in var.databases : ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", db.identifier, { label = "${k} cpu", stat = "Average" }]],
            [for k, db in var.databases : ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", db.identifier, { label = "${k} connections", stat = "Maximum", yAxis = "right" }]],
          )
        }
      },
      {
        type = "metric"
        properties = {
          title  = "Database free storage, GiB"
          region = var.region
          view   = "timeSeries"
          period = 300
          stat   = "Minimum"
          metrics = [
            for k, db in var.databases :
            ["AWS/RDS", "FreeStorageSpace", "DBInstanceIdentifier", db.identifier, { label = k }]
          ]
        }
      },
    ]],

    var.documentdb == null ? [] : [[
      {
        type = "metric"
        properties = {
          title  = "DocumentDB CPU and connections"
          region = var.region
          view   = "timeSeries"
          period = 300
          metrics = concat(
            [for i in range(var.documentdb.instance_count) : ["AWS/DocDB", "CPUUtilization", "DBInstanceIdentifier", var.documentdb.instance_identifiers[i], { label = "instance ${i + 1} cpu", stat = "Average" }]],
            [for i in range(var.documentdb.instance_count) : ["AWS/DocDB", "DatabaseConnections", "DBInstanceIdentifier", var.documentdb.instance_identifiers[i], { label = "instance ${i + 1} connections", stat = "Maximum", yAxis = "right" }]],
          )
        }
      },
      {
        type = "metric"
        properties = {
          title  = "DocumentDB cache hit ratio and memory"
          region = var.region
          view   = "timeSeries"
          period = 300
          metrics = concat(
            [for i in range(var.documentdb.instance_count) : ["AWS/DocDB", "BufferCacheHitRatio", "DBInstanceIdentifier", var.documentdb.instance_identifiers[i], { label = "instance ${i + 1} hit ratio", stat = "Average" }]],
            [for i in range(var.documentdb.instance_count) : ["AWS/DocDB", "FreeableMemory", "DBInstanceIdentifier", var.documentdb.instance_identifiers[i], { label = "instance ${i + 1} free memory", stat = "Minimum", yAxis = "right" }]],
          )
          annotations = {
            horizontal = [{ label = "hit ratio alarm", value = local.th.docdb_cache_hit_percent }]
          }
        }
      },
    ]],

    var.cache == null ? [] : [[
      {
        type = "metric"
        properties = {
          title  = "Cache CPU and memory"
          region = var.region
          view   = "timeSeries"
          period = 300
          stat   = "Average"
          metrics = concat(
            [for i in range(var.cache.node_count) : ["AWS/ElastiCache", "EngineCPUUtilization", "CacheClusterId", var.cache.member_clusters[i], { label = "node ${i + 1} cpu" }]],
            [for i in range(var.cache.node_count) : ["AWS/ElastiCache", "DatabaseMemoryUsagePercentage", "CacheClusterId", var.cache.member_clusters[i], { label = "node ${i + 1} memory", yAxis = "right" }]],
          )
        }
      },
      {
        type = "metric"
        properties = {
          title  = "Cache evictions and hit rate"
          region = var.region
          view   = "timeSeries"
          period = 300
          metrics = concat(
            [for i in range(var.cache.node_count) : ["AWS/ElastiCache", "Evictions", "CacheClusterId", var.cache.member_clusters[i], { label = "node ${i + 1} evictions", stat = "Sum" }]],
            [for i in range(var.cache.node_count) : ["AWS/ElastiCache", "CacheHitRate", "CacheClusterId", var.cache.member_clusters[i], { label = "node ${i + 1} hit rate", stat = "Average", yAxis = "right" }]],
          )
        }
      },
    ]],

    var.kafka == null ? [] : [[
      {
        type = "metric"
        properties = {
          title  = "Broker disk used, percent"
          region = var.region
          view   = "timeSeries"
          period = 300
          stat   = "Maximum"
          metrics = [
            for i in range(var.kafka.broker_count) :
            ["AWS/Kafka", "KafkaDataLogsDiskUsed", "Cluster Name", var.kafka.cluster_name, "Broker ID", tostring(i + 1), { label = "broker ${i + 1}" }]
          ]
          annotations = {
            horizontal = [{ label = "alarm", value = local.th.kafka_disk_percent }]
          }
        }
      },
      {
        type = "metric"
        properties = {
          title  = "Broker health"
          region = var.region
          view   = "timeSeries"
          period = 300
          stat   = "Maximum"
          metrics = [
            ["AWS/Kafka", "OfflinePartitionsCount", "Cluster Name", var.kafka.cluster_name, { label = "offline partitions" }],
            [".", "UnderReplicatedPartitions", ".", ".", { label = "under-replicated" }],
            [".", "ActiveControllerCount", ".", ".", { label = "active controllers" }],
          ]
        }
      },
    ]],

    length(var.nat_gateway_ids) == 0 ? [] : [[
      {
        type = "metric"
        properties = {
          title  = "NAT bytes processed, the hourly cost signal"
          region = var.region
          view   = "timeSeries"
          period = 3600
          stat   = "Sum"
          metrics = concat(
            [for i in range(length(var.nat_gateway_ids)) : ["AWS/NATGateway", "BytesOutToDestination", "NatGatewayId", var.nat_gateway_ids[i], { label = "gateway ${i + 1} out" }]],
            [for i in range(length(var.nat_gateway_ids)) : ["AWS/NATGateway", "BytesInFromDestination", "NatGatewayId", var.nat_gateway_ids[i], { label = "gateway ${i + 1} in" }]],
          )
          annotations = {
            horizontal = [{ label = "alarm", value = local.th.nat_bytes_per_hour }]
          }
        }
      },
    ]],

    length(local.log_metrics) == 0 ? [] : [[
      {
        type = "metric"
        properties = {
          title   = "Signals read out of the logs"
          region  = var.region
          view    = "timeSeries"
          period  = 300
          stat    = "Sum"
          metrics = local.log_metrics
        }
      },
    ]],
  )

  # Built separately because which of these exist depends on what the module was
  # handed, and an empty metrics list renders as a broken widget rather than an
  # empty one.
  log_metrics = concat(
    local.app_errors_enabled ? [[local.metric_namespace, "ApplicationErrors", { label = "application errors" }]] : [],
    local.session_sudo_enabled ? [[local.metric_namespace, "BastionPrivilegedCommands", { label = "sudo in a bastion session" }]] : [],
    local.flow_rejects_enabled ? [[local.metric_namespace, "RejectedFlows", { label = "rejected flows" }]] : [],
  )
}

locals {
  # Rows are laid out top to bottom in the order above, and a row with a single
  # widget stretches to the full 24-column grid rather than leaving a hole.
  has_anything_to_show = (
    var.alb != null ||
    var.ecs != null ||
    length(var.databases) > 0 ||
    var.documentdb != null ||
    var.cache != null ||
    var.kafka != null ||
    length(var.nat_gateway_ids) > 0 ||
    local.app_errors_enabled ||
    local.session_sudo_enabled ||
    local.flow_rejects_enabled
  )

  dashboard_widgets = flatten([
    for row_index, row in local.dashboard_rows : [
      for col_index, widget in row : merge(widget, {
        x      = col_index * (24 / length(row))
        y      = row_index * local.dash_height
        width  = 24 / length(row)
        height = local.dash_height
      })
    ]
  ])
}

resource "aws_cloudwatch_dashboard" "this" {
  # Handed nothing to watch, this would otherwise create an empty dashboard,
  # which is worse than no dashboard: it looks like monitoring.
  #
  # Gated on what was passed in rather than on length(dashboard_widgets): the
  # widgets carry ARNs and ids that only exist after apply, so their count is
  # not something a plan can know.
  count = var.enable_dashboard && local.has_anything_to_show ? 1 : 0

  dashboard_name = "${var.name}-overview"
  dashboard_body = jsonencode({ widgets = local.dashboard_widgets })
}
