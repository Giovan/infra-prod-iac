# ---------------------------------------------------------------------------
# Cost guardrails
#
# Three layers, because they fail in different ways:
#
#   Budget, forecast threshold  — catches a peak while the month is still
#                                 running. The single most useful one.
#   Cost anomaly detection      — catches a service that triples while the
#                                 total stays under budget, which a fixed
#                                 threshold cannot see.
#   Estimated-charges alarm     — a plain CloudWatch alarm, so it lands in the
#                                 same place as everything else and works even
#                                 if Cost Explorer is not enabled here.
#
# Plus an opt-in budget action, which is the only one of the four that can
# actually stop spend rather than describe it.
#
# All of it is account-scoped. Two environments in one account should enable it
# in one of them, or filter each budget by a cost allocation tag.
# ---------------------------------------------------------------------------

locals {
  budget_enabled = var.enable_cost_guardrails

  # Budgets, Cost Explorer and AWS/Billing all live in us-east-2 regardless of
  # where the workload runs, which is why this module takes a second provider.
  budget_notifications = concat(
    [for pct in var.budget_actual_thresholds : {
      key       = "actual-${pct}"
      type      = "ACTUAL"
      threshold = pct
    }],
    [{
      key       = "forecast-${var.budget_forecast_threshold}"
      type      = "FORECASTED"
      threshold = var.budget_forecast_threshold
    }],
  )
}

resource "aws_budgets_budget" "monthly" {
  count = local.budget_enabled ? 1 : 0

  provider = aws.us_east_1

  name         = "${var.name}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  # Credits and refunds are not spend the team can influence, and including
  # them makes the forecast jump around for reasons nobody can act on.
  cost_types {
    include_credit             = false
    include_refund             = false
    include_discount           = true
    include_other_subscription = true
    include_recurring          = true
    include_subscription       = true
    include_support            = true
    include_tax                = true
    include_upfront            = true
    use_amortized              = false
    use_blended                = false
  }

  dynamic "cost_filter" {
    for_each = var.budget_tag_filter

    content {
      name = "TagKeyValue"

      # Budgets wants the literal form user:<key>$<value>.
      values = [format("user:%s$%s", cost_filter.key, cost_filter.value)]
    }
  }

  dynamic "notification" {
    for_each = { for n in local.budget_notifications : n.key => n }

    content {
      comparison_operator       = "GREATER_THAN"
      threshold                 = notification.value.threshold
      threshold_type            = "PERCENTAGE"
      notification_type         = notification.value.type
      subscriber_sns_topic_arns = local.alarm_actions

      # Only when there is no topic to carry them, otherwise every threshold
      # arrives twice.
      subscriber_email_addresses = local.has_topic ? [] : var.alert_emails
    }
  }
}

# --- Cost anomaly detection ------------------------------------------------

resource "aws_ce_anomaly_monitor" "service" {
  count = var.enable_cost_guardrails && var.enable_cost_anomaly_detection ? 1 : 0

  provider = aws.us_east_1

  name              = "${var.name}-service-spend"
  monitor_type      = "DIMENSIONAL"
  monitor_dimension = "SERVICE"

  tags = local.tags
}

resource "aws_ce_anomaly_subscription" "alerts" {
  count = var.enable_cost_guardrails && var.enable_cost_anomaly_detection && local.has_topic ? 1 : 0

  provider = aws.us_east_1

  name             = "${var.name}-cost-anomalies"
  frequency        = "IMMEDIATE"
  monitor_arn_list = [aws_ce_anomaly_monitor.service[0].arn]

  subscriber {
    type    = "SNS"
    address = local.topic_arn
  }

  # Without a threshold every rounding error pages someone, and the alert stops
  # being read within a week.
  threshold_expression {
    dimension {
      key           = "ANOMALY_TOTAL_IMPACT_ABSOLUTE"
      match_options = ["GREATER_THAN_OR_EQUAL"]
      values        = [tostring(var.anomaly_impact_threshold_usd)]
    }
  }

  tags = local.tags

  # IMMEDIATE frequency is only valid with an SNS subscriber, and SNS will not
  # accept the publish until the topic policy names costalerts.amazonaws.com.
  depends_on = [aws_sns_topic_policy.alerts]
}

# --- Estimated charges -----------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "estimated_charges" {
  count = var.enable_cost_guardrails && var.enable_billing_alarm ? 1 : 0

  provider = aws.us_east_1

  alarm_name        = "${var.name}-estimated-charges"
  alarm_description = "Month-to-date estimated charges have passed the monthly budget. The metric only exists once billing alerts are enabled in the billing console."

  namespace   = "AWS/Billing"
  metric_name = "EstimatedCharges"
  statistic   = "Maximum"
  dimensions  = { Currency = "USD" }

  # AWS/Billing updates a few times a day, so a short period would spend most of
  # its life in INSUFFICIENT_DATA.
  period              = 21600
  evaluation_periods  = 1
  threshold           = var.monthly_budget_usd
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.ok_actions

  tags = local.tags
}

# --- Budget action ---------------------------------------------------------
#
# The one guardrail here that can refuse spend rather than report it. It denies
# the API calls that create new expensive things; it does not touch the
# autoscaling already in flight, because those calls are made by service-linked
# roles this policy is not attached to.

locals {
  budget_action_enabled = (
    var.enable_cost_guardrails &&
    var.enable_budget_action &&
    length(var.budget_action_roles) > 0 &&
    local.has_topic
  )
}

data "aws_iam_policy_document" "budget_deny" {
  count = local.budget_action_enabled ? 1 : 0

  statement {
    sid    = "DenyNewExpensiveResources"
    effect = "Deny"

    actions = [
      "ec2:RunInstances",
      "rds:CreateDBInstance",
      "rds:CreateDBCluster",
      "elasticache:CreateReplicationGroup",
      "elasticache:CreateCacheCluster",
      "kafka:CreateCluster",
      "kafka:CreateClusterV2",
      "ecs:RunTask",
      "ecs:CreateService",
      "elasticloadbalancing:CreateLoadBalancer",
      "eks:CreateCluster",
      "sagemaker:CreateNotebookInstance",
      "sagemaker:CreateEndpoint",
    ]

    resources = ["*"]
  }
}

resource "aws_iam_policy" "budget_deny" {
  count = local.budget_action_enabled ? 1 : 0

  name_prefix = "${substr(var.name, 0, 20)}-budget-brake-"
  description = "Attached to selected roles when the ${var.name} budget action fires"
  policy      = data.aws_iam_policy_document.budget_deny[0].json

  tags = local.tags
}

data "aws_iam_policy_document" "budget_action_assume" {
  count = local.budget_action_enabled ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
  }
}

data "aws_iam_policy_document" "budget_action_permissions" {
  count = local.budget_action_enabled ? 1 : 0

  statement {
    sid    = "AttachAndDetachTheBrake"
    effect = "Allow"

    actions = [
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
      "iam:ListAttachedRolePolicies",
    ]

    resources = [
      for role in var.budget_action_roles :
      "arn:${data.aws_partition.current.partition}:iam::${var.account_id}:role/${role}"
    ]
  }
}

resource "aws_iam_role" "budget_action" {
  count = local.budget_action_enabled ? 1 : 0

  name_prefix        = "${substr(var.name, 0, 22)}-budget-"
  description        = "Role AWS Budgets assumes to apply the ${var.name} spend brake"
  assume_role_policy = data.aws_iam_policy_document.budget_action_assume[0].json

  tags = local.tags
}

resource "aws_iam_role_policy" "budget_action" {
  count = local.budget_action_enabled ? 1 : 0

  name   = "apply-budget-brake"
  role   = aws_iam_role.budget_action[0].id
  policy = data.aws_iam_policy_document.budget_action_permissions[0].json
}

resource "aws_budgets_budget_action" "brake" {
  count = local.budget_action_enabled ? 1 : 0

  provider = aws.us_east_1

  budget_name        = aws_budgets_budget.monthly[0].name
  action_type        = "APPLY_IAM_POLICY"
  approval_model     = var.budget_action_approval_model
  notification_type  = "ACTUAL"
  execution_role_arn = aws_iam_role.budget_action[0].arn

  action_threshold {
    action_threshold_type  = "PERCENTAGE"
    action_threshold_value = var.budget_action_threshold_percent
  }

  definition {
    iam_action_definition {
      policy_arn = aws_iam_policy.budget_deny[0].arn
      roles      = var.budget_action_roles
    }
  }

  subscriber {
    subscription_type = "SNS"
    address           = local.topic_arn
  }
}
