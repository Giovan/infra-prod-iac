# ---------------------------------------------------------------------------
# VPC canary — a silent tripwire inside the network
#
# A minimal instance in the data tier that listens on all TCP ports. Nobody
# legitimate should ever connect to it. Any inbound packet triggers a
# high-severity alarm, telling the team someone is scanning inside the VPC.
#
# No IAM role, no egress, no user data. The CloudWatch NetworkPacketsIn
# metric comes from the hypervisor, not the instance, so it works without
# an agent or any permissions.
# ---------------------------------------------------------------------------

data "aws_ssm_parameter" "canary_ami" {
  name = var.ami_ssm_parameter
}

resource "aws_security_group" "canary" {
  name_prefix = "${var.name}-canary-"
  description = "Honeypot canary. Accepts all TCP from the VPC; any connection is an alarm."
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-canary" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "canary" {
  security_group_id = aws_security_group.canary.id
  description       = "All TCP from VPC - any connection triggers an alarm"
  cidr_ipv4         = var.vpc_cidr
  from_port         = 0
  to_port           = 65535
  ip_protocol       = "tcp"
}

resource "aws_instance" "canary" {
  ami                    = data.aws_ssm_parameter.canary_ami.value
  instance_type          = "t4g.nano"
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.canary.id]

  associate_public_ip_address = false
  monitoring                  = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 8
    encrypted             = true
    kms_key_id            = var.kms_key_arn
    delete_on_termination = true
  }

  tags = merge(local.tags, { Name = "${var.name}-canary" })

  lifecycle {
    ignore_changes = [ami]
  }
}
