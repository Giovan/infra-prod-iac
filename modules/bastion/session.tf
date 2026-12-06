# ---------------------------------------------------------------------------
# Session Manager preferences
#
# Creating the log group is not enough: Session Manager only streams a shell
# transcript when the *document* the session is started with asks it to. The
# account-wide default document (SSM-SessionManagerRunShell) is a singleton, so
# this module ships its own Session document instead. Every access path the
# repo hands out names it explicitly, and the operator policy below refuses to
# start a session with any other document, which is what makes the transcript
# non-optional rather than a convention.
# ---------------------------------------------------------------------------

resource "aws_ssm_document" "session" {
  name            = "${var.name}-bastion-shell"
  document_type   = "Session"
  document_format = "JSON"

  content = jsonencode({
    schemaVersion = "1.0"
    description   = "Logged interactive shell on the ${var.name} bastion"
    sessionType   = "Standard_Stream"

    inputs = {
      cloudWatchLogGroupName      = aws_cloudwatch_log_group.sessions.name
      cloudWatchStreamingEnabled  = true
      cloudWatchEncryptionEnabled = var.kms_key_arn != null

      # Encrypts the session channel itself with the workload key, on top of the
      # TLS the agent already uses. Both ends need kms:GenerateDataKey: the
      # instance role gets it below, humans get it from the operator policy.
      kmsKeyId = var.kms_key_arn == null ? "" : var.kms_key_arn

      s3BucketName        = ""
      s3KeyPrefix         = ""
      s3EncryptionEnabled = true

      idleSessionTimeout = tostring(var.session_idle_timeout_minutes)
      maxSessionDuration = tostring(var.session_max_duration_minutes)

      # Sessions run as ssm-user. Nobody connects as root, and sudo use shows up
      # in the transcript.
      runAsEnabled     = false
      runAsDefaultUser = ""

      shellProfile = {
        linux   = var.session_shell_profile
        windows = ""
      }
    }
  })

  tags = merge(local.tags, { Name = "${var.name}-bastion-shell" })
}

# Port forwarding, one document per declared target, with the remote host baked
# into the document rather than passed as a parameter. The generic
# AWS-StartPortForwardingSessionToRemoteHost document would let anyone who can
# open a session tunnel to any address the bastion can reach; these cannot leave
# the endpoints the stack actually built.
resource "aws_ssm_document" "port_forward" {
  for_each = var.port_forward_targets

  name            = "${var.name}-forward-${each.key}"
  document_type   = "Session"
  document_format = "JSON"

  content = jsonencode({
    schemaVersion = "1.0"
    description   = "Forward a local port to ${each.key} through the ${var.name} bastion"
    sessionType   = "Port"

    parameters = {
      localPortNumber = {
        type           = "String"
        description    = "Port to listen on locally"
        default        = tostring(each.value.local_port)
        allowedPattern = "^([0-9]|[1-9][0-9]{1,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])$"
      }
    }

    properties = {
      type            = "LocalPortForwarding"
      host            = each.value.host
      portNumber      = tostring(each.value.port)
      localPortNumber = "{{localPortNumber}}"
    }
  })

  tags = merge(local.tags, { Name = "${var.name}-forward-${each.key}" })
}

# Optional, and off by default because it is account-wide: two environments in
# one account would fight over it. Turn it on in exactly one environment if you
# also want a bare `aws ssm start-session` — one that names no document — to be
# logged, for instances this module does not own.
resource "aws_ssm_document" "account_default" {
  count = var.manage_account_session_defaults ? 1 : 0

  name            = "SSM-SessionManagerRunShell"
  document_type   = "Session"
  document_format = "JSON"

  content = jsonencode({
    schemaVersion = "1.0"
    description   = "Account default session preferences, managed by Terraform"
    sessionType   = "Standard_Stream"

    inputs = {
      cloudWatchLogGroupName      = aws_cloudwatch_log_group.sessions.name
      cloudWatchStreamingEnabled  = true
      cloudWatchEncryptionEnabled = var.kms_key_arn != null
      kmsKeyId                    = var.kms_key_arn == null ? "" : var.kms_key_arn
      s3BucketName                = ""
      s3KeyPrefix                 = ""
      s3EncryptionEnabled         = true
      idleSessionTimeout          = tostring(var.session_idle_timeout_minutes)
      maxSessionDuration          = tostring(var.session_max_duration_minutes)
      runAsEnabled                = false
      runAsDefaultUser            = ""
      shellProfile                = { linux = var.session_shell_profile, windows = "" }
    }
  })

  tags = local.tags
}

# ---------------------------------------------------------------------------
# What the instance needs in order to be logged
#
# AmazonSSMManagedInstanceCore carries no CloudWatch Logs permissions at all, so
# without this the agent silently fails to stream and the log group stays empty.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "sessions" {
  statement {
    sid    = "StreamSessionTranscript"
    effect = "Allow"

    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
    ]

    resources = ["${aws_cloudwatch_log_group.sessions.arn}:*"]
  }

  statement {
    sid       = "DiscoverLogGroup"
    effect    = "Allow"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["*"]
  }

  dynamic "statement" {
    for_each = var.kms_key_arn != null ? [var.kms_key_arn] : []

    content {
      sid    = "EncryptSessionData"
      effect = "Allow"

      # GenerateDataKey for the session channel and the encrypted log group,
      # Decrypt so the agent can read back what it wrote.
      actions   = ["kms:GenerateDataKey", "kms:Decrypt", "kms:Encrypt", "kms:DescribeKey"]
      resources = [statement.value]
    }
  }
}

resource "aws_iam_role_policy" "sessions" {
  name   = "log-sessions"
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.sessions.json
}

# ---------------------------------------------------------------------------
# Patching
#
# The user data only patches at first boot. Without a schedule the box drifts
# for as long as it lives, which for a long-lived bastion is the whole point of
# the risk. Patch Manager reports compliance either way, so an unpatched bastion
# becomes visible rather than merely likely.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "patching" {
  count = var.enable_patching ? 1 : 0

  statement {
    sid     = "ReadPatchBaselineContent"
    effect  = "Allow"
    actions = ["s3:GetObject"]

    # The documented buckets Patch Manager and the agent fetch from. Scoped to
    # this region so the grant does not read as "all of S3".
    resources = [
      "arn:${data.aws_partition.current.partition}:s3:::aws-ssm-${var.region}/*",
      "arn:${data.aws_partition.current.partition}:s3:::amazon-ssm-${var.region}/*",
      "arn:${data.aws_partition.current.partition}:s3:::amazon-ssm-packages-${var.region}/*",
      "arn:${data.aws_partition.current.partition}:s3:::aws-ssm-document-attachments-${var.region}/*",
      "arn:${data.aws_partition.current.partition}:s3:::aws-patch-manager-${var.region}/*",
      "arn:${data.aws_partition.current.partition}:s3:::patch-baseline-snapshot-${var.region}/*",
      "arn:${data.aws_partition.current.partition}:s3:::${var.region}-birdwatcher-prod/*",
    ]
  }
}

resource "aws_iam_role_policy" "patching" {
  count = var.enable_patching ? 1 : 0

  name   = "patch-baseline-content"
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.patching[0].json
}

resource "aws_ssm_association" "patch" {
  count = var.enable_patching ? 1 : 0

  name             = "AWS-RunPatchBaseline"
  association_name = "${substr(var.name, 0, 40)}-bastion-patch"

  schedule_expression         = var.patch_schedule
  apply_only_at_cron_interval = true
  compliance_severity         = "HIGH"

  max_concurrency = "1"
  max_errors      = "1"

  parameters = {
    Operation    = "Install"
    RebootOption = var.patch_reboot_option
  }

  targets {
    key    = "InstanceIds"
    values = [aws_instance.this.id]
  }
}

# ---------------------------------------------------------------------------
# Who may connect
#
# Attach this to whatever your humans assume. Three things it does that a bare
# ssm:StartSession grant does not:
#
#   1. Scopes the instance to this bastion, so it is not a key to every managed
#      instance in the account.
#   2. Lists only the logged documents as usable resources and pairs that with
#      ssm:SessionDocumentAccessCheck, which makes SSM refuse a session started
#      with any document the caller was not explicitly granted. That closes the
#      hole where someone bypasses the transcript, or tunnels somewhere else,
#      by naming a different document.
#   3. Limits terminating and resuming to the caller's own sessions.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "operator" {
  count = var.create_operator_policy ? 1 : 0

  statement {
    sid       = "StartLoggedSessionOnThisBastionOnly"
    effect    = "Allow"
    actions   = ["ssm:StartSession"]
    resources = concat([aws_instance.this.arn], local.session_document_arns)

    condition {
      test     = "Bool"
      variable = "ssm:SessionDocumentAccessCheck"
      values   = ["true"]
    }
  }

  statement {
    sid       = "ReadSessionDocuments"
    effect    = "Allow"
    actions   = ["ssm:GetDocument", "ssm:DescribeDocument"]
    resources = local.session_document_arns
  }

  statement {
    sid    = "ManageOwnSessionsOnly"
    effect = "Allow"

    actions = [
      "ssm:TerminateSession",
      "ssm:ResumeSession",
    ]

    # Session ids are prefixed with the caller's identity, which is what makes
    # this a per-caller grant rather than "may kill anyone's session".
    resources = ["arn:${data.aws_partition.current.partition}:ssm:*:*:session/&{aws:userid}-*"]
  }

  statement {
    sid    = "DiscoverTheTarget"
    effect = "Allow"

    # None of these support resource-level permissions; they are read-only and
    # are what the CLI and console need to resolve an instance id.
    actions = [
      "ssm:DescribeSessions",
      "ssm:GetConnectionStatus",
      "ssm:DescribeInstanceInformation",
      "ssm:DescribeInstanceProperties",
      "ec2:DescribeInstances",
    ]

    resources = ["*"]
  }

  dynamic "statement" {
    for_each = var.kms_key_arn != null ? [var.kms_key_arn] : []

    content {
      sid    = "EncryptOwnSessionChannel"
      effect = "Allow"

      # The client half of kmsKeyId in the session document. Without it the
      # session is refused rather than downgraded to unencrypted.
      actions   = ["kms:GenerateDataKey", "kms:Decrypt", "kms:DescribeKey"]
      resources = [statement.value]
    }
  }

  dynamic "statement" {
    for_each = length(var.readable_secret_arns) > 0 && var.operator_may_read_secrets ? [1] : []

    content {
      sid       = "ReadDatabaseCredentials"
      effect    = "Allow"
      actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
      resources = var.readable_secret_arns
    }
  }
}

resource "aws_iam_policy" "operator" {
  count = var.create_operator_policy ? 1 : 0

  # A fixed name, not name_prefix: an Identity Center permission set attaches
  # a customer managed policy by name, in every account it is assigned to.
  name        = "${var.name}-bastion-operator"
  description = "Start a logged Session Manager session on the ${var.name} bastion"
  policy      = data.aws_iam_policy_document.operator[0].json

  tags = local.tags
}
