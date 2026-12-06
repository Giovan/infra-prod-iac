# ---------------------------------------------------------------------------
# ECS Action Logs: the permission every cluster's delivery writes under
#
# Vended logs are written by delivery.logs.amazonaws.com, which a log group
# admits through an account-level CloudWatch Logs resource policy. One policy
# covers the whole /aws/vendedlogs/ecs/action-logs/ prefix, so each cluster
# (the platform's own below, and every app's) only adds its group and
# delivery. The conditions pin the writer to deliveries of this account.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "ecs_action_logs" {
  count = var.enable_ecs_action_logs ? 1 : 0

  statement {
    sid     = "AWSLogDeliveryWriteEcsActionLogs"
    actions = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = [
      "arn:aws:logs:${var.region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/vendedlogs/ecs/action-logs/*:log-stream:*",
    ]

    principals {
      type        = "Service"
      identifiers = ["delivery.logs.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:logs:${var.region}:${data.aws_caller_identity.current.account_id}:*"]
    }
  }
}

resource "aws_cloudwatch_log_resource_policy" "ecs_action_logs" {
  count = var.enable_ecs_action_logs ? 1 : 0

  policy_name     = "${local.name_prefix}-ecs-action-logs"
  policy_document = data.aws_iam_policy_document.ecs_action_logs[0].json
}

locals {
  ecs_action_logs = {
    enabled              = var.enable_ecs_action_logs
    resource_policy_name = var.enable_ecs_action_logs ? aws_cloudwatch_log_resource_policy.ecs_action_logs[0].policy_name : null
  }
}
