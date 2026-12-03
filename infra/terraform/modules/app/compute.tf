# Private API instances: launch template + Auto Scaling group behind the ALB.
#
# Two kinds of change reach the fleet:
#   - App releases: GitHub Actions -> SSM Run Command -> facebyyou-deploy
#     (blue/green per instance, no instance replacement).
#   - Host changes (this file, user_data, AMI): new launch template version ->
#     ASG instance refresh (launch new healthy instances before terminating old).

data "aws_ssm_parameter" "al2023_ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_security_group" "app" {
  name        = "${local.name}-app-sg"
  description = "API instances: HTTP from the ALB only; no SSH (use SSM Session Manager)"
  vpc_id      = var.vpc_id

  tags = { Name = "${local.name}-app-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  description                  = "Nginx from the ALB"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.alb.id
}

resource "aws_vpc_security_group_egress_rule" "app_https" {
  security_group_id = aws_security_group.app.id
  description       = "HTTPS out: AWS APIs, ECR, LLM API, Firebase, OS packages"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "app_http" {
  security_group_id = aws_security_group.app.id
  description       = "HTTP out (OS package mirrors)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

locals {
  user_data = templatefile("${local.repo_root}/deploy/user_data.sh.tftpl", {
    environment        = var.environment
    aws_region         = local.region
    ecr_repository_uri = aws_ecr_repository.api.repository_url
    param_prefix       = local.param_prefix
    app_secret_id      = aws_secretsmanager_secret.app.arn
    firebase_secret_id = aws_secretsmanager_secret.firebase.arn
    api_log_group      = aws_cloudwatch_log_group.api.name
    cw_agent_param     = aws_ssm_parameter.cw_agent.name
    deploy_script      = file("${local.repo_root}/deploy/facebyyou-deploy.sh")
    unit_file          = file("${local.repo_root}/deploy/facebyyou-api@.service")
    nginx_site         = file("${local.repo_root}/deploy/nginx.conf")
  })
}

resource "aws_launch_template" "api" {
  name_prefix   = "${local.name}-api-"
  image_id      = nonsensitive(data.aws_ssm_parameter.al2023_ami.value)
  instance_type = var.instance_type
  user_data     = base64encode(local.user_data)

  iam_instance_profile {
    arn = aws_iam_instance_profile.api.arn
  }

  network_interfaces {
    # Public IP only when instances run in public subnets (no-NAT dev setup).
    # Inbound is still limited to the ALB by the security group.
    associate_public_ip_address = var.instances_in_public_subnets
    security_groups             = [aws_security_group.app.id]
    delete_on_termination       = true
  }

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 2          # containers reach the instance role through one extra hop
    http_endpoint               = "enabled"
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = var.root_volume_size_gb
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  monitoring {
    enabled = var.detailed_monitoring
  }

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name        = "${local.name}-api"
      Service     = local.service_tag
      Environment = var.environment
    }
  }

  tag_specifications {
    resource_type = "volume"
    tags = {
      Name        = "${local.name}-api"
      Environment = var.environment
    }
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_autoscaling_group" "api" {
  name                      = "${local.name}-api"
  vpc_zone_identifier       = var.instances_in_public_subnets ? var.public_subnet_ids : var.private_subnet_ids
  min_size                  = var.asg_min_size
  max_size                  = var.asg_max_size
  desired_capacity          = var.asg_desired_capacity
  target_group_arns         = [aws_lb_target_group.api.arn]
  health_check_type         = "ELB"
  health_check_grace_period = 600 # first boot pulls a ~1.5 GB image
  default_instance_warmup   = 300

  # On-demand: the launch template as-is.
  dynamic "launch_template" {
    for_each = var.use_spot ? [] : [1]
    content {
      id      = aws_launch_template.api.id
      version = aws_launch_template.api.latest_version
    }
  }

  # Spot (dev): ~70% cheaper; several similar types so capacity is available.
  # An interrupted instance is simply replaced by the ASG.
  dynamic "mixed_instances_policy" {
    for_each = var.use_spot ? [1] : []
    content {
      instances_distribution {
        on_demand_base_capacity                  = 0
        on_demand_percentage_above_base_capacity = 0
        spot_allocation_strategy                 = "price-capacity-optimized"
      }
      launch_template {
        launch_template_specification {
          launch_template_id = aws_launch_template.api.id
          version            = aws_launch_template.api.latest_version
        }
        dynamic "override" {
          for_each = distinct(concat([var.instance_type], var.spot_instance_types))
          content {
            instance_type = override.value
          }
        }
      }
    }
  }

  capacity_rebalance = var.use_spot

  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 100 # launch replacements before terminating
      max_healthy_percentage = 200
      instance_warmup        = 300
      auto_rollback          = true
    }
  }

  enabled_metrics = [
    "GroupDesiredCapacity",
    "GroupInServiceInstances",
    "GroupMinSize",
    "GroupMaxSize",
    "GroupTotalInstances",
  ]

  dynamic "tag" {
    for_each = {
      Name        = "${local.name}-api"
      Service     = local.service_tag
      Environment = var.environment
    }
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }

  lifecycle {
    # Target tracking owns desired capacity after creation.
    ignore_changes = [desired_capacity]
  }
}

resource "aws_autoscaling_policy" "cpu" {
  name                   = "${local.name}-cpu-target"
  autoscaling_group_name = aws_autoscaling_group.api.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = var.cpu_target_utilization
  }
}
