data "aws_region" "current" {}

# ---------------------------------------------------------------------------
# 1. WAF — scanner traffic hitting honeypot paths
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "waf_honeypot" {
  alarm_name          = "${var.name}-honeypot-path-hit"
  alarm_description   = "Scanner traffic on honeypot paths exceeded threshold. Review WAF logs: aws-waf-logs-${var.name}-honeypot."
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "BlockedRequests"
  namespace           = "AWS/WAFV2"
  period              = 300
  statistic           = "Sum"
  threshold           = var.waf_alarm_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    WebACL = aws_wafv2_web_acl.honeypot.name
    Region = data.aws_region.current.region
  }

  alarm_actions = [var.sns_topic_arn]
  ok_actions    = [var.sns_topic_arn]

  tags = local.tags
}

# ---------------------------------------------------------------------------
# 2. VPC canary — any network packet reaching the decoy instance
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "canary_network" {
  alarm_name          = "${var.name}-canary-network-activity"
  alarm_description   = "The VPC canary received traffic — someone is scanning inside the network. Investigate immediately."
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "NetworkPacketsIn"
  namespace           = "AWS/EC2"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  treat_missing_data  = "notBreaching"

  dimensions = {
    InstanceId = aws_instance.canary.id
  }

  alarm_actions = [var.sns_topic_arn]

  tags = local.tags
}

# ---------------------------------------------------------------------------
# 3. Canary credential — any attempt to read the honeypot secret
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "canary_credential" {
  alarm_name          = "${var.name}-canary-credential-accessed"
  alarm_description   = "Someone read the honeypot secret from Secrets Manager. Possible breach — investigate immediately."
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "TriggeredRules"
  namespace           = "AWS/Events"
  period              = 60
  statistic           = "Sum"
  threshold           = 0
  treat_missing_data  = "notBreaching"

  dimensions = {
    RuleName = aws_cloudwatch_event_rule.canary_secret.name
  }

  alarm_actions = [var.sns_topic_arn]

  tags = local.tags
}
