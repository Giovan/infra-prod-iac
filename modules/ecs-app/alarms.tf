# ---------------------------------------------------------------------------
# Per-app alarms
#
# Five, on the shared alert topic. Deliberately fewer than the platform's own
# set: the shared stack already watches the databases, the cache, the brokers,
# the NAT gateways and the load balancer as a whole. What is left is what only
# this application can tell you.
#
# treat_missing_data is "notBreaching" on the utilisation alarms — a service
# scaled to zero tasks publishes nothing, and an idle QA app should not page.
# The running-count alarm is the one that does treat silence as a problem.
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "cpu" {
  alarm_name        = "${var.name}-cpu"
  alarm_description = "Average CPU across ${var.app}'s tasks. Sustained saturation means the autoscaler is already at work, or has hit max_count."

  namespace   = "AWS/ECS"
  metric_name = "CPUUtilization"
  statistic   = "Average"

  dimensions = {
    ClusterName = module.service.cluster_name
    ServiceName = module.service.service_name
  }

  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarm_cpu_percent
  period              = 300
  evaluation_periods  = var.alarm_evaluation_periods
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "memory" {
  alarm_name        = "${var.name}-memory"
  alarm_description = "Average memory across ${var.app}'s tasks. Unlike CPU this rarely recovers on its own — a container over its memory limit is killed and restarted."

  namespace   = "AWS/ECS"
  metric_name = "MemoryUtilization"
  statistic   = "Average"

  dimensions = {
    ClusterName = module.service.cluster_name
    ServiceName = module.service.service_name
  }

  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarm_memory_percent
  period              = 300
  evaluation_periods  = var.alarm_evaluation_periods
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = local.tags
}

# The floor, not the desired count: autoscaling owns the count above it, so
# only dropping below the floor means something is actually wrong.
#
# RunningTaskCount is a Container Insights metric. With Insights off (QA, for
# cost) the target group's HealthyHostCount stands in: a task that runs but
# fails its health check is not serving either, so for a load-balanced service
# the two disagree only in the direction worth knowing about.
locals {
  floor_metric = var.container_insights ? {
    namespace   = "ECS/ContainerInsights"
    metric_name = "RunningTaskCount"
    dimensions = tomap({
      ClusterName = module.service.cluster_name
      ServiceName = module.service.service_name
    })
    } : {
    namespace   = "AWS/ApplicationELB"
    metric_name = "HealthyHostCount"
    dimensions = tomap({
      TargetGroup  = aws_lb_target_group.this.arn_suffix
      LoadBalancer = var.alb_arn_suffix
    })
  }
}

resource "aws_cloudwatch_metric_alarm" "task_count" {
  alarm_name        = "${var.name}-tasks-below-floor"
  alarm_description = "${var.app} has fewer than ${coalesce(var.min_count, var.desired_count)} ${var.container_insights ? "running tasks" : "healthy targets"}. Either placement is failing or tasks are crash-looping; the service events and the app log group say which."

  namespace   = local.floor_metric.namespace
  metric_name = local.floor_metric.metric_name
  statistic   = "Minimum"

  dimensions = local.floor_metric.dimensions

  comparison_operator = "LessThanThreshold"
  threshold           = coalesce(var.min_count, var.desired_count)
  period              = 300
  evaluation_periods  = var.alarm_evaluation_periods

  # The one alarm here that treats silence as failure: no metric at all from a
  # service that should be running tasks is the outage, not the absence of one.
  treat_missing_data = "breaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "unhealthy_hosts" {
  alarm_name        = "${var.name}-unhealthy-targets"
  alarm_description = "Targets failing ${var.app}'s health check at ${var.health_check_path}. The load balancer has stopped sending them traffic; if this equals the task count the host is returning 5xx to everyone."

  namespace   = "AWS/ApplicationELB"
  metric_name = "UnHealthyHostCount"
  statistic   = "Maximum"

  dimensions = {
    TargetGroup  = aws_lb_target_group.this.arn_suffix
    LoadBalancer = var.alb_arn_suffix
  }

  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  period              = 300
  evaluation_periods  = var.alarm_evaluation_periods
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = local.tags
}

# Target 5xx rather than ELB 5xx: this counts responses the application itself
# produced, which is the app's problem. The shared stack already alarms on the
# load balancer's own 5xx, which is a different failure.
resource "aws_cloudwatch_metric_alarm" "target_5xx" {
  alarm_name        = "${var.name}-target-5xx"
  alarm_description = "${var.app} returned 5xx responses. These came from the container, not the load balancer."

  namespace   = "AWS/ApplicationELB"
  metric_name = "HTTPCode_Target_5XX_Count"
  statistic   = "Sum"

  dimensions = {
    TargetGroup  = aws_lb_target_group.this.arn_suffix
    LoadBalancer = var.alb_arn_suffix
  }

  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarm_target_5xx_count
  period              = 300
  evaluation_periods  = var.alarm_evaluation_periods
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = local.tags
}
