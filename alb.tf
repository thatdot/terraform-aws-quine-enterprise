# -----------------------------------------------------------------------------
# Application Load Balancer
# -----------------------------------------------------------------------------
# This file defines the ALB, target group, and listeners.
# HTTPS is on by default, with HTTP redirected to it. See acm.tf for the certificate.
# -----------------------------------------------------------------------------

# Application Load Balancer
resource "aws_lb" "main" {
  name               = "${var.project_name}-alb"
  internal           = var.internal_alb
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = local.subnet_ids

  enable_deletion_protection = var.enable_deletion_protection

  tags = merge(
    local.common_tags,
    {
      Name = "${var.project_name}-alb"
    }
  )
}

# Target Group
resource "aws_lb_target_group" "main" {
  # The name changes with the protocol, because a change of protocol replaces
  # the target group and the new one is created before the old one is destroyed.
  name        = local.backend_tls_enabled ? "${var.project_name}-tls" : "${var.project_name}-tg"
  port        = var.container_port
  protocol    = local.backend_tls_enabled ? "HTTPS" : "HTTP"
  vpc_id      = local.vpc_id
  target_type = "ip"

  health_check {
    enabled             = true
    healthy_threshold   = var.health_check_healthy_threshold
    unhealthy_threshold = var.health_check_unhealthy_threshold
    timeout             = var.health_check_timeout
    interval            = var.health_check_interval
    path                = var.health_check_path
    protocol            = local.backend_tls_enabled ? "HTTPS" : "HTTP"
    matcher             = "200-299"
  }

  deregistration_delay = var.deregistration_delay

  tags = merge(
    local.common_tags,
    {
      Name = "${var.project_name}-tg"
    }
  )

  lifecycle {
    create_before_destroy = true
  }
}

# HTTP Listener
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  # If HTTPS is enabled, redirect HTTP to HTTPS; otherwise, forward to target group
  dynamic "default_action" {
    for_each = var.enable_https ? [1] : []
    content {
      type = "redirect"
      redirect {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }
  }

  dynamic "default_action" {
    for_each = var.enable_https ? [] : [1]
    content {
      type             = "forward"
      target_group_arn = aws_lb_target_group.main.arn
    }
  }

  tags = local.common_tags
}

# HTTPS Listener (on unless enable_https is false)
resource "aws_lb_listener" "https" {
  count = var.enable_https ? 1 : 0

  load_balancer_arn = aws_lb.main.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = var.ssl_policy
  certificate_arn   = local.certificate_arn

  lifecycle {
    precondition {
      condition     = local.create_certificate || var.certificate_arn != null
      error_message = "create_certificate is false, so HTTPS needs your own certificate: set certificate_arn, or set enable_https = false to serve plain HTTP."
    }
  }

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.main.arn
  }

  tags = local.common_tags
}
