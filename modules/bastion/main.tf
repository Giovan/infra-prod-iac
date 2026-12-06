data "aws_ssm_parameter" "ami" {
  name = var.ami_ssm_parameter
}

data "aws_partition" "current" {}

locals {
  tags = merge(var.tags, { module = "bastion" })

  # Every document a human is allowed to open a session with. Paired with
  # ssm:SessionDocumentAccessCheck in the operator policy, this is the list that
  # makes the shell transcript and the tunnel destinations non-negotiable.
  session_document_arns = concat(
    [aws_ssm_document.session.arn],
    [for doc in aws_ssm_document.port_forward : doc.arn],
  )

  user_data = <<-EOT
    #!/bin/bash
    set -euo pipefail
    dnf -y update
    dnf -y install ${var.postgresql_client_package} jq
  EOT
}

# ---------------------------------------------------------------------------
# Networking
# ---------------------------------------------------------------------------

resource "aws_security_group" "this" {
  name_prefix = "${var.name}-bastion-"
  description = "Infra-team bastion. No inbound rules: access is Session Manager only."
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-bastion" })

  lifecycle {
    create_before_destroy = true
  }
}

# There is deliberately no ingress rule. Sessions arrive over the SSM agent's
# outbound connection, so nothing has to be opened towards this instance.
resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.this.id
  description       = "Systems Manager, Secrets Manager and package mirrors"
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "http" {
  security_group_id = aws_security_group.this.id
  description       = "Package mirrors"
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "data_tier" {
  for_each = var.data_tier_ports

  security_group_id = aws_security_group.this.id
  description       = "${each.key} inside the VPC"
  cidr_ipv4         = var.vpc_cidr
  from_port         = each.value
  to_port           = each.value
  ip_protocol       = "tcp"
}

# ---------------------------------------------------------------------------
# IAM
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "this" {
  name_prefix        = "${substr(var.name, 0, 20)}-bastion-"
  description        = "Session Manager managed instance role for the ${var.name} bastion"
  assume_role_policy = data.aws_iam_policy_document.assume.json

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.this.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "secrets" {
  count = length(var.readable_secret_arns) > 0 ? 1 : 0

  statement {
    sid       = "ReadDatabaseCredentials"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = var.readable_secret_arns
  }

  dynamic "statement" {
    for_each = var.kms_key_arn != null ? [var.kms_key_arn] : []

    content {
      sid       = "DecryptCredentials"
      effect    = "Allow"
      actions   = ["kms:Decrypt"]
      resources = [statement.value]
    }
  }
}

resource "aws_iam_role_policy" "secrets" {
  count = length(var.readable_secret_arns) > 0 ? 1 : 0

  name   = "read-database-credentials"
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.secrets[0].json
}

resource "aws_iam_instance_profile" "this" {
  name_prefix = "${substr(var.name, 0, 20)}-bastion-"
  role        = aws_iam_role.this.name

  tags = local.tags

  lifecycle {
    create_before_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Instance
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "sessions" {
  name              = "/aws/ssm/${var.name}/bastion-sessions"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = local.tags
}

resource "aws_instance" "this" {
  ami                    = data.aws_ssm_parameter.ami.value
  instance_type          = var.instance_type
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.this.id]
  iam_instance_profile   = aws_iam_instance_profile.this.name

  associate_public_ip_address = false
  monitoring                  = true
  ebs_optimized               = true

  user_data                   = local.user_data
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size
    encrypted             = true
    kms_key_id            = var.kms_key_arn
    delete_on_termination = true
  }

  tags = merge(local.tags, { Name = "${var.name}-bastion" })

  lifecycle {
    # The AMI comes from /aws/service/ami-amazon-linux-latest/..., which
    # resolves to whatever Amazon published most recently. Without this, every
    # plan made after a new AL2023 release wants to replace the bastion — and
    # the bastion is the thing a dozen people tunnel through during working
    # hours. An unrelated apply should not take it away from them.
    #
    # Nothing is lost by ignoring it. enable_patching runs Patch Manager against
    # the running instance, so packages stay current in place; the base image
    # only decides where a REBUILD starts from. Rebuild deliberately when you
    # want the newer image, at a time you choose:
    #
    #   terraform -chdir=stacks/20-workload taint 'module.bastion[0].aws_instance.this'
    #   make workload-apply ENV=qa
    #
    # user_data_replace_on_change stays true above, so a change to what the
    # bastion actually runs still replaces it. That is a change someone made on
    # purpose; a new AMI upstream is not.
    ignore_changes = [ami]
  }
}
