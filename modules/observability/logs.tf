# ---------------------------------------------------------------------------
# Log-derived metrics
#
# The stack already ships logs from every tier. Nothing was reading them, which
# makes them an archive rather than monitoring. These three filters turn the
# lines somebody would actually go looking for after an incident into metrics
# that say so at the time.
# ---------------------------------------------------------------------------

locals {
  metric_namespace = "${var.name}/logs"

  # All three read only variables and object presence, never a value that the
  # provider fills in, so they stay usable as counts.
  app_errors_enabled   = var.enable_log_metric_filters && var.ecs != null
  session_sudo_enabled = var.enable_log_metric_filters && var.bastion != null && try(var.bastion.session_log_group, null) != null
  flow_rejects_enabled = var.enable_log_metric_filters && var.enable_flow_log_alarm && var.flow_log_group_name != null
}

# --- Application errors ----------------------------------------------------

resource "aws_cloudwatch_log_metric_filter" "app_errors" {
  count = local.app_errors_enabled ? 1 : 0

  name           = "${var.name}-app-errors"
  log_group_name = var.ecs.log_group_name
  pattern        = var.app_error_pattern

  metric_transformation {
    name          = "ApplicationErrors"
    namespace     = local.metric_namespace
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "app_errors" {
  count = local.app_errors_enabled ? 1 : 0

  alarm_name        = "${var.name}-app-error-rate"
  alarm_description = "Error lines in the container logs are above ${local.th.app_error_count} in five minutes. Catches the failures that never reach the load balancer as a 5xx: a background job, a consumer, a retry loop that eventually succeeds."

  namespace   = local.metric_namespace
  metric_name = aws_cloudwatch_log_metric_filter.app_errors[0].metric_transformation[0].name
  statistic   = "Sum"

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.app_error_count
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

# --- Privilege escalation inside a bastion session -------------------------
#
# Only works because the bastion's session document streams a transcript. It is
# the payoff for wiring that up: root activity on the box that reaches the
# databases is now a metric rather than something you would have to go and read.

resource "aws_cloudwatch_log_metric_filter" "session_sudo" {
  count = local.session_sudo_enabled ? 1 : 0

  name           = "${var.name}-bastion-sudo"
  log_group_name = var.bastion.session_log_group
  pattern        = "?sudo ?\"su -\""

  metric_transformation {
    name          = "BastionPrivilegedCommands"
    namespace     = local.metric_namespace
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "session_sudo" {
  count = local.session_sudo_enabled ? 1 : 0

  alarm_name        = "${var.name}-bastion-privileged-command"
  alarm_description = "Somebody used sudo in a bastion session. Expected during maintenance and worth a second pair of eyes every time: the transcript is in the session log group, and CloudTrail says who opened the session."

  namespace   = local.metric_namespace
  metric_name = aws_cloudwatch_log_metric_filter.session_sudo[0].metric_transformation[0].name
  statistic   = "Sum"

  period              = local.period
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

# --- Rejected flows --------------------------------------------------------

resource "aws_cloudwatch_log_metric_filter" "flow_rejects" {
  count = local.flow_rejects_enabled ? 1 : 0

  name           = "${var.name}-flow-rejects"
  log_group_name = var.flow_log_group_name

  # Positional, matching the default flow log format's action field.
  pattern = "[version, account, eni, source, destination, srcport, destport, protocol, packets, bytes, windowstart, windowend, action=REJECT, flowlogstatus]"

  metric_transformation {
    name          = "RejectedFlows"
    namespace     = local.metric_namespace
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "flow_rejects" {
  count = local.flow_rejects_enabled ? 1 : 0

  alarm_name        = "${var.name}-rejected-flows"
  alarm_description = "A burst of packets rejected by security groups or NACLs. Usually a misconfigured client rather than an attack, and noisy in an account with a public load balancer, which is why it is off by default."

  namespace   = local.metric_namespace
  metric_name = aws_cloudwatch_log_metric_filter.flow_rejects[0].metric_transformation[0].name
  statistic   = "Sum"

  period              = local.period
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = local.th.flow_log_rejects
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}
