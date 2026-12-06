# ---------------------------------------------------------------------------
# API tests for one environment
#
# One CodeBuild project runs tests/api (newman over the curated Postman
# collections) against the public QA hostnames. Three things start it:
#
#   - an ECS deployment completing on any app of this platform (EventBridge,
#     the app slug is read from the service ARN), so a deployment from
#     `make app-apply` is tested the same way as one from a pipeline;
#   - a schedule, for a full run of every app and tier;
#   - the image pipelines' Test stage (tools/ecr-pipelines), which names the
#     app it just deployed.
#
# The runner sits in the platform's private subnets so its traffic leaves
# through the NAT gateways: two fixed addresses a Cloudflare WAF rule can skip
# the managed challenge for. The tests themselves are uploaded from tests/api
# on every apply, so this stack is also how a change to the collections ships.
#
#   make ci-apply ENV=qa
# ---------------------------------------------------------------------------

locals {
  platform = data.terraform_remote_state.platform.outputs.platform
  name     = "${local.platform.name_prefix}-api-tests"

  common_tags = merge(var.tags, {
    project     = local.platform.project
    environment = local.platform.environment
    managed_by  = "terraform"
    stack       = "35-ci"
  })

  # Everything under tests/api except what a local run produces.
  bundle_dir = "${path.module}/../../tests/api"
  bundle_files = {
    for f in fileset(local.bundle_dir, "**") : f => f
    if !startswith(f, "reports/") && !startswith(f, "raw/") && !strcontains(f, "__pycache__") && !endswith(f, ".pyc")
  }
  content_types = {
    json = "application/json"
    sh   = "text/x-shellscript"
    py   = "text/x-python"
    md   = "text/markdown"
  }

  identities_secret_name = coalesce(var.identities_secret_name, "${local.platform.environment}/ci/api-tests")

  # Only this platform's services: service/<prefix>-<app>-cluster/<prefix>-<app>-svc
  service_arn_prefix = "arn:${data.aws_partition.current.partition}:ecs:${local.platform.region}:${local.platform.account_id}:service/${local.platform.name_prefix}-"

  alarm_actions = local.platform.alert_topic_arn == null ? [] : [local.platform.alert_topic_arn]
}

# ---------------------------------------------------------------------------
# The test bundle: tests/api, uploaded as-is
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "bundle" {
  bucket = "${local.name}-${local.platform.account_id}"
}

resource "aws_s3_bucket_public_access_block" "bundle" {
  bucket                  = aws_s3_bucket.bundle.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "bundle" {
  bucket = aws_s3_bucket.bundle.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

data "aws_iam_policy_document" "bundle" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.bundle.arn,
      "${aws_s3_bucket.bundle.arn}/*",
    ]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "bundle" {
  bucket = aws_s3_bucket.bundle.id
  policy = data.aws_iam_policy_document.bundle.json

  depends_on = [aws_s3_bucket_public_access_block.bundle]
}

resource "aws_s3_object" "bundle" {
  for_each = local.bundle_files

  bucket       = aws_s3_bucket.bundle.id
  key          = "${var.bundle_prefix}/${each.key}"
  source       = "${local.bundle_dir}/${each.key}"
  etag         = filemd5("${local.bundle_dir}/${each.key}")
  content_type = lookup(local.content_types, element(split(".", each.key), length(split(".", each.key)) - 1), "application/octet-stream")
}

# ---------------------------------------------------------------------------
# Secret: QA identities and the Cloudflare header
#
# Created empty. The value is set once by hand (see the put_identities_command
# output) and never read by Terraform, so it is not in any state file.
# ---------------------------------------------------------------------------

resource "aws_secretsmanager_secret" "identities" {
  name                    = local.identities_secret_name
  description             = "API test identities for ${local.platform.environment}. JSON keys: QA_PHONE, QA_PIN, QA_FIREBASE_ID, QA_FIREBASE_CM, QA_DEVICE_ID, QA_EVENTS_EMAIL, QA_EVENTS_PASSWORD, CI_HEADER_NAME, CI_HEADER_VALUE. Any key may be absent; the matching tests are skipped."
  recovery_window_in_days = 7
}

# ---------------------------------------------------------------------------
# Runner: network, role, logs, project
# ---------------------------------------------------------------------------

resource "aws_security_group" "codebuild" {
  name        = "${local.name}-codebuild"
  description = "Egress for the API test runner"
  vpc_id      = local.platform.vpc_id

  tags = { Name = "${local.name}-codebuild" }
}

resource "aws_vpc_security_group_egress_rule" "codebuild" {
  security_group_id = aws_security_group.codebuild.id
  description       = "To the public QA hostnames and npm, through the NAT gateways"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_cloudwatch_log_group" "codebuild" {
  name              = "/aws/codebuild/${local.name}"
  retention_in_days = coalesce(var.log_retention_days, local.platform.log_retention_days)
}

data "aws_iam_policy_document" "codebuild_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["codebuild.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "codebuild" {
  name               = "${local.name}-codebuild"
  assume_role_policy = data.aws_iam_policy_document.codebuild_assume.json
}

data "aws_iam_policy_document" "codebuild" {
  statement {
    sid     = "Logs"
    actions = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = [
      aws_cloudwatch_log_group.codebuild.arn,
      "${aws_cloudwatch_log_group.codebuild.arn}:*",
    ]
  }

  statement {
    sid     = "Bundle"
    actions = ["s3:GetObject", "s3:ListBucket"]
    resources = [
      aws_s3_bucket.bundle.arn,
      "${aws_s3_bucket.bundle.arn}/*",
    ]
  }

  # CodePipeline's CodeBuild action always hands over an input artifact. The
  # tests never open it, but the download happens before the buildspec runs.
  statement {
    sid     = "PipelineArtifacts"
    actions = ["s3:GetObject", "s3:GetObjectVersion", "s3:GetBucketLocation", "s3:ListBucket"]
    resources = flatten([
      for p in var.pipeline_artifact_bucket_patterns : [
        "arn:${data.aws_partition.current.partition}:s3:::${p}",
        "arn:${data.aws_partition.current.partition}:s3:::${p}/*",
      ]
    ])
  }

  statement {
    sid       = "PipelineArtifactsKms"
    actions   = ["kms:Decrypt"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${local.platform.region}.amazonaws.com"]
    }
  }

  statement {
    sid       = "Identities"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.identities.arn]
  }

  # JUnit output becomes a CodeBuild test report, one report group per project.
  statement {
    sid = "Reports"
    actions = [
      "codebuild:CreateReportGroup",
      "codebuild:CreateReport",
      "codebuild:UpdateReport",
      "codebuild:BatchPutTestCases",
      "codebuild:BatchPutCodeCoverages",
    ]
    resources = ["arn:${data.aws_partition.current.partition}:codebuild:${local.platform.region}:${local.platform.account_id}:report-group/${local.name}-*"]
  }

  # What a project needs to run inside a VPC.
  statement {
    sid = "VpcNetworkInterfaces"
    actions = [
      "ec2:CreateNetworkInterface",
      "ec2:DeleteNetworkInterface",
      "ec2:DescribeDhcpOptions",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DescribeSecurityGroups",
      "ec2:DescribeSubnets",
      "ec2:DescribeVpcs",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "VpcNetworkInterfacePermission"
    actions   = ["ec2:CreateNetworkInterfacePermission"]
    resources = ["arn:${data.aws_partition.current.partition}:ec2:${local.platform.region}:${local.platform.account_id}:network-interface/*"]

    condition {
      test     = "StringEquals"
      variable = "ec2:AuthorizedService"
      values   = ["codebuild.amazonaws.com"]
    }

    condition {
      test     = "ArnEquals"
      variable = "ec2:Subnet"
      values   = [for s in local.platform.app_subnet_ids : "arn:${data.aws_partition.current.partition}:ec2:${local.platform.region}:${local.platform.account_id}:subnet/${s}"]
    }
  }
}

resource "aws_iam_role_policy" "codebuild" {
  name   = "api-tests"
  role   = aws_iam_role.codebuild.id
  policy = data.aws_iam_policy_document.codebuild.json
}

resource "aws_codebuild_project" "tests" {
  name          = local.name
  description   = "Runs tests/api against ${local.platform.environment}: after every ECS deployment, on a schedule, and from the image pipelines' Test stage."
  service_role  = aws_iam_role.codebuild.arn
  build_timeout = var.build_timeout_minutes

  artifacts {
    type = "NO_ARTIFACTS"
  }

  environment {
    compute_type = var.compute_type
    image        = var.image
    type         = var.environment_type

    environment_variable {
      name  = "BUNDLE_BUCKET"
      value = aws_s3_bucket.bundle.bucket
    }
    environment_variable {
      name  = "BUNDLE_PREFIX"
      value = var.bundle_prefix
    }
    environment_variable {
      name  = "API_TEST_ENV"
      value = local.platform.environment
    }
    # Overridden per run: the Test stage and the deployment rule name one app.
    environment_variable {
      name  = "API_TEST_APPS"
      value = "all"
    }
    environment_variable {
      name  = "API_TEST_SERVICE_ARN"
      value = ""
    }
    environment_variable {
      name  = "API_TEST_TIERS"
      value = var.tiers
    }
    environment_variable {
      name  = "ECS_NAME_PREFIX"
      value = local.platform.name_prefix
    }
    environment_variable {
      name  = "IDENTITIES_SECRET_ARN"
      value = aws_secretsmanager_secret.identities.arn
    }
    environment_variable {
      name  = "NEWMAN_VERSION"
      value = var.newman_version
    }
  }

  # The buildspec is inline so that a build started by CodePipeline, which
  # swaps in the pipeline's artifact as the source, still runs this and not a
  # file it would look for in the application repository.
  source {
    type      = "NO_SOURCE"
    buildspec = file("${path.module}/buildspec.yml")
  }

  vpc_config {
    vpc_id             = local.platform.vpc_id
    subnets            = local.platform.app_subnet_ids
    security_group_ids = [aws_security_group.codebuild.id]
  }

  logs_config {
    cloudwatch_logs {
      status     = "ENABLED"
      group_name = aws_cloudwatch_log_group.codebuild.name
    }
  }

  depends_on = [aws_iam_role_policy.codebuild]
}

# ---------------------------------------------------------------------------
# Triggers
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "events_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "events" {
  name               = "${local.name}-events"
  assume_role_policy = data.aws_iam_policy_document.events_assume.json
}

data "aws_iam_policy_document" "events" {
  statement {
    actions   = ["codebuild:StartBuild"]
    resources = [aws_codebuild_project.tests.arn]
  }
}

resource "aws_iam_role_policy" "events" {
  name   = "start-api-tests"
  role   = aws_iam_role.events.id
  policy = data.aws_iam_policy_document.events.json
}

# Deployment events are emitted for services with the circuit breaker on,
# which every service from modules/ecs-service has.
resource "aws_cloudwatch_event_rule" "deployment_completed" {
  count = var.run_on_deployment_events ? 1 : 0

  name        = "${local.name}-on-deployment"
  description = "Run the API tests for an app of ${local.platform.name_prefix} whose ECS deployment just completed"

  event_pattern = jsonencode({
    source        = ["aws.ecs"]
    "detail-type" = ["ECS Deployment State Change"]
    detail        = { eventName = ["SERVICE_DEPLOYMENT_COMPLETED"] }
    resources     = [{ prefix = local.service_arn_prefix }]
  })
}

resource "aws_cloudwatch_event_target" "deployment_completed" {
  count = var.run_on_deployment_events ? 1 : 0

  rule     = aws_cloudwatch_event_rule.deployment_completed[0].name
  arn      = aws_codebuild_project.tests.arn
  role_arn = aws_iam_role.events.arn

  # The service ARN travels as an environment variable; run.sh takes the app
  # slug out of it.
  input_transformer {
    input_paths    = { service = "$.resources[0]" }
    input_template = "{\"environmentVariablesOverride\":[{\"name\":\"API_TEST_SERVICE_ARN\",\"type\":\"PLAINTEXT\",\"value\":<service>}]}"
  }
}

resource "aws_cloudwatch_event_rule" "schedule" {
  count = var.schedule_expression == null ? 0 : 1

  name                = "${local.name}-schedule"
  description         = "Full API test run of every app of ${local.platform.name_prefix}"
  schedule_expression = var.schedule_expression
}

resource "aws_cloudwatch_event_target" "schedule" {
  count = var.schedule_expression == null ? 0 : 1

  rule     = aws_cloudwatch_event_rule.schedule[0].name
  arn      = aws_codebuild_project.tests.arn
  role_arn = aws_iam_role.events.arn
}

# ---------------------------------------------------------------------------
# Alerting: a failed run reaches the same topic as every other alarm
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "failed" {
  count = var.alarm_on_failure ? 1 : 0

  alarm_name          = "${local.name}-failed"
  alarm_description   = "An API test run against ${local.platform.environment} failed. The report group ${local.name}-api-tests lists the failing requests; the build log says which app and tier."
  namespace           = "AWS/CodeBuild"
  metric_name         = "FailedBuilds"
  dimensions          = { ProjectName = aws_codebuild_project.tests.name }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions
}
