# ---------------------------------------------------------------------------
# EC2 capacity provider
#
# Only created when compute_mode is "ec2". ECS owns the desired capacity of the
# autoscaling group through managed scaling: it launches instances when tasks
# cannot be placed and drains them when the fleet is over-provisioned.
# ---------------------------------------------------------------------------

data "aws_ssm_parameter" "ecs_ami" {
  count = local.ec2 ? 1 : 0

  name = var.ec2_ami_ssm_parameter
}

# The instance ENI, not the task ENI. Under awsvpc networking each task gets its
# own ENI carrying the service security group, so the load balancer never talks
# to this one. It only needs outbound access for the ECS agent and image pulls.
resource "aws_security_group" "instance" {
  count = local.ec2 ? 1 : 0

  name_prefix = "${var.name}-ecs-host-"
  description = "ECS container instances. No inbound; outbound for agent, ECR and SSM."
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-ecs-host" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_egress_rule" "instance_outbound" {
  count = local.ec2 ? 1 : 0

  security_group_id = aws_security_group.instance[0].id
  description       = "ECS agent, ECR, CloudWatch Logs and Session Manager"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

data "aws_iam_policy_document" "instance_assume" {
  count = local.ec2 ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance" {
  count = local.ec2 ? 1 : 0

  name_prefix        = "${substr(var.name, 0, 22)}-host-"
  description        = "ECS container instance role for ${var.name}"
  assume_role_policy = data.aws_iam_policy_document.instance_assume[0].json

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "instance_ecs" {
  count = local.ec2 ? 1 : 0

  role       = aws_iam_role.instance[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEC2ContainerServiceforEC2Role"
}

# Lets the infra team reach a container instance through Session Manager for
# host-level debugging, without opening SSH anywhere.
resource "aws_iam_role_policy_attachment" "instance_ssm" {
  count = local.ec2 ? 1 : 0

  role       = aws_iam_role.instance[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "instance" {
  count = local.ec2 ? 1 : 0

  name_prefix = "${substr(var.name, 0, 22)}-host-"
  role        = aws_iam_role.instance[0].name

  tags = local.tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_launch_template" "this" {
  count = local.ec2 ? 1 : 0

  name_prefix = "${var.name}-ecs-"
  description = "ECS container instances for ${var.name}"

  image_id      = data.aws_ssm_parameter.ecs_ami[0].value
  instance_type = var.ec2_instance_types[0]

  vpc_security_group_ids = [aws_security_group.instance[0].id]

  iam_instance_profile {
    arn = aws_iam_instance_profile.instance[0].arn
  }

  user_data = base64encode(<<-EOT
    #!/bin/bash
    echo "ECS_CLUSTER=${aws_ecs_cluster.this.name}" >> /etc/ecs/ecs.config
    echo "ECS_ENABLE_SPOT_INSTANCE_DRAINING=true" >> /etc/ecs/ecs.config
    echo "ECS_ENABLE_CONTAINER_METADATA=true" >> /etc/ecs/ecs.config
    echo "ECS_IMAGE_PULL_BEHAVIOR=prefer-cached" >> /etc/ecs/ecs.config
  EOT
  )

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
    # 2, not 1: the ECS agent and task metadata endpoint run in containers, so
    # the request crosses one extra network hop before reaching IMDS.
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "enabled"
  }

  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      volume_type           = "gp3"
      volume_size           = var.ec2_root_volume_size
      encrypted             = true
      kms_key_id            = var.kms_key_arn
      delete_on_termination = true
    }
  }

  monitoring {
    enabled = true
  }

  tag_specifications {
    resource_type = "instance"
    tags          = merge(local.tags, { Name = "${var.name}-ecs-host" })
  }

  tag_specifications {
    resource_type = "volume"
    tags          = merge(local.tags, { Name = "${var.name}-ecs-host" })
  }

  tags = local.tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_autoscaling_group" "this" {
  count = local.ec2 ? 1 : 0

  name_prefix         = "${var.name}-ecs-"
  vpc_zone_identifier = var.subnet_ids

  min_size = var.ec2_min_size
  max_size = var.ec2_max_size

  health_check_type         = "EC2"
  health_check_grace_period = 300

  # Required by managed_termination_protection: ECS decides which instances are
  # safe to remove, based on what is still running on them.
  protect_from_scale_in = true

  # Act on the Spot two-minute interruption notice instead of waiting for the
  # instance to disappear.
  capacity_rebalance = true

  mixed_instances_policy {
    instances_distribution {
      on_demand_base_capacity                  = var.ec2_on_demand_base_capacity
      on_demand_percentage_above_base_capacity = var.ec2_on_demand_percentage_above_base
      spot_allocation_strategy                 = "price-capacity-optimized"
    }

    launch_template {
      launch_template_specification {
        launch_template_id = aws_launch_template.this[0].id
        version            = aws_launch_template.this[0].latest_version
      }

      # More types means more Spot capacity pools to draw from, which is the
      # main lever on how often Spot reclaims happen.
      dynamic "override" {
        for_each = var.ec2_instance_types

        content {
          instance_type = override.value
        }
      }
    }
  }

  # A new AMI in the SSM parameter changes the launch template, which rolls the
  # fleet one batch at a time rather than leaving hosts unpatched. A launch
  # template change is always a refresh trigger, so it needs no entry here.
  instance_refresh {
    strategy = "Rolling"

    preferences {
      min_healthy_percentage = 90
      instance_warmup        = 300
    }
  }

  tag {
    key                 = "AmazonECSManaged"
    value               = ""
    propagate_at_launch = true
  }

  dynamic "tag" {
    for_each = merge(local.tags, { Name = "${var.name}-ecs-host" })

    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }

  lifecycle {
    create_before_destroy = true

    # Managed scaling owns this once the capacity provider is attached.
    ignore_changes = [desired_capacity]
  }
}

resource "aws_ecs_capacity_provider" "ec2" {
  count = local.ec2 ? 1 : 0

  name = "${var.name}-ec2"

  auto_scaling_group_provider {
    auto_scaling_group_arn = aws_autoscaling_group.this[0].arn

    # ECS may only terminate instances with nothing left running on them.
    managed_termination_protection = "ENABLED"

    # Tasks are drained off an instance before it is removed, whether the
    # removal is a scale-in or a Spot reclaim.
    managed_draining = "ENABLED"

    managed_scaling {
      status                    = "ENABLED"
      target_capacity           = var.ec2_target_capacity
      minimum_scaling_step_size = 1
      maximum_scaling_step_size = 10
      instance_warmup_period    = 300
    }
  }

  tags = local.tags
}
