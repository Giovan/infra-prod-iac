# ---------------------------------------------------------------------------
# Canary credentials — a tripwire in Secrets Manager
#
# A realistic-looking secret that no legitimate workload ever reads. The name
# looks like a leftover production credential — irresistible to anyone who
# has listed secrets after a breach. Any GetSecretValue call triggers an
# EventBridge rule, and the CloudWatch alarm fires to the team.
# ---------------------------------------------------------------------------

resource "aws_secretsmanager_secret" "canary" {
  name        = "${var.name}/database/legacy-admin"
  description = "CANARY — do not use. Any read triggers a security alarm."
  kms_key_id  = var.kms_key_arn

  tags = merge(local.tags, { honeypot = "true" })
}

resource "aws_secretsmanager_secret_version" "canary" {
  secret_id = aws_secretsmanager_secret.canary.id
  secret_string = jsonencode({
    engine   = "postgres"
    host     = "legacy-primary.internal"
    port     = 5432
    username = "admin"
    password = "CANARY-TOKEN-DO-NOT-USE"
    dbname   = "production"
  })
}

# EventBridge catches GetSecretValue on this secret. The TriggeredRules
# metric drives a CloudWatch alarm (see alarms.tf) rather than publishing
# directly to SNS, which would need an SNS topic policy change.
resource "aws_cloudwatch_event_rule" "canary_secret" {
  name        = "${var.name}-canary-credential-accessed"
  description = "Fires when the honeypot secret is read from Secrets Manager."

  event_pattern = jsonencode({
    source      = ["aws.secretsmanager"]
    detail-type = ["AWS API Call via CloudTrail"]
    detail = {
      eventName = ["GetSecretValue", "BatchGetSecretValue"]
      requestParameters = {
        secretId = [
          aws_secretsmanager_secret.canary.arn,
          aws_secretsmanager_secret.canary.name,
        ]
      }
    }
  })

  tags = local.tags
}
