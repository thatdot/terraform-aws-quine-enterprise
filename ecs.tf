# -----------------------------------------------------------------------------
# ECS Resources
# -----------------------------------------------------------------------------
# This file defines the ECS cluster, task definition, and service.
# Uses AWS Fargate for serverless container execution.
# -----------------------------------------------------------------------------

# CloudWatch Log Group for ECS
resource "aws_cloudwatch_log_group" "ecs" {
  name              = "/ecs/${var.project_name}"
  retention_in_days = var.log_retention_days

  tags = merge(
    local.common_tags,
    {
      Name = "${var.project_name}-logs"
    }
  )
}

# ECS Cluster
resource "aws_ecs_cluster" "main" {
  name = local.cluster_name

  setting {
    name  = "containerInsights"
    value = var.enable_container_insights ? "enabled" : "disabled"
  }

  tags = merge(
    local.common_tags,
    {
      Name = local.cluster_name
    }
  )
}

# ECS Cluster Capacity Providers
resource "aws_ecs_cluster_capacity_providers" "main" {
  cluster_name = aws_ecs_cluster.main.name

  capacity_providers = ["FARGATE", "FARGATE_SPOT"]

  default_capacity_provider_strategy {
    base              = 1
    weight            = 100
    capacity_provider = "FARGATE"
  }
}

# The Quine Enterprise container
locals {
  main_container_definition = {
    name      = var.container_name
    image     = var.container_image
    cpu       = var.container_cpu
    memory    = var.container_memory
    essential = true

    # Port mappings include the container port (for HTTP API) and optionally
    # cluster ports for multi-member mode:
    # - cluster_port (25520): Pekko/Akka remoting after cluster formation
    # - cluster_management_port (7626): HTTP-based bootstrap contact point discovery
    portMappings = concat(
      [
        {
          containerPort = var.container_port
          hostPort      = var.container_port
          protocol      = "tcp"
          name          = "http"
        }
      ],
      local.is_multi_member_cluster ? [
        {
          containerPort = var.cluster_port
          hostPort      = var.cluster_port
          protocol      = "tcp"
          name          = "cluster"
        },
        {
          containerPort = var.cluster_management_port
          hostPort      = var.cluster_management_port
          protocol      = "tcp"
          name          = "cluster-bootstrap"
        }
      ] : []
    )

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.ecs.name
        "awslogs-region"        = local.aws_region
        "awslogs-stream-prefix" = "ecs"
      }
    }

    environment = local.container_environment

    secrets = local.container_secrets

    healthCheck = {
      command     = local.container_health_check_command
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 60
    }
  }
}

# The task's containers: Quine Enterprise, plus an init container for each TLS
# feature that is on
locals {
  # Mounts and start-up dependencies that the init containers add to the Quine
  # Enterprise container. A key is left out when its list is empty, so that a
  # task without init containers keeps the plain container definition.
  main_container_init_settings = {
    for key, value in {
      mountPoints = concat(
        local.cluster_tls_enabled ? local.cluster_tls_main_container_settings.mountPoints : [],
        local.backend_tls_enabled ? local.backend_tls_main_container_settings.mountPoints : [],
      )
      dependsOn = concat(
        local.cluster_tls_enabled ? local.cluster_tls_main_container_settings.dependsOn : [],
        local.backend_tls_enabled ? local.backend_tls_main_container_settings.dependsOn : [],
      )
    } : key => value if length(value) > 0
  }

  container_definitions = concat(
    [merge(local.main_container_definition, local.main_container_init_settings)],
    local.cluster_tls_enabled ? [local.cluster_tls_init_container_definition] : [],
    local.backend_tls_enabled ? [local.backend_tls_init_container_definition] : [],
  )
}

# ECS Task Definition
resource "aws_ecs_task_definition" "main" {
  family                   = "${var.project_name}-task"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = var.container_cpu
  memory                   = var.container_memory
  execution_role_arn       = aws_iam_role.ecs_task_execution_role.arn
  task_role_arn            = aws_iam_role.ecs_task_role.arn

  # With cluster transport TLS or backend TLS, the main container reads files
  # that an init container wrote to a shared volume.
  container_definitions = jsonencode(local.container_definitions)

  # Task-scoped volumes that carry the TLS files between containers
  dynamic "volume" {
    for_each = concat(
      local.cluster_tls_enabled ? [local.cluster_tls_volume_name] : [],
      local.backend_tls_enabled ? [local.backend_tls_volume_name] : [],
    )
    content {
      name = volume.value
    }
  }

  tags = merge(
    local.common_tags,
    {
      Name = "${var.project_name}-task"
    }
  )

  lifecycle {
    precondition {
      condition     = length(distinct(local.container_variable_names)) == length(local.container_variable_names)
      error_message = "Container environment variable and secret names must be unique, including the ones the module sets itself (such as JDK_JAVA_OPTIONS). Pass JVM options through java_opts and the license key through license_key_secret_arn."
    }

    precondition {
      condition     = !local.backend_tls_enabled || !contains([var.container_port, var.cluster_port, var.cluster_management_port], local.backend_tls_health_port)
      error_message = "With backend TLS on, port 8081 is used for the container health check. Choose another container_port, cluster_port or cluster_management_port, or set enable_backend_tls = false."
    }

    precondition {
      condition     = !local.cluster_tls_enabled || local.create_cluster_tls_certificates || var.cluster_tls_secret_arn != null
      error_message = "create_cluster_tls_certificates is false, so cluster TLS needs your own certificates: set cluster_tls_secret_arn, or set enable_cluster_tls = false to leave cluster traffic unencrypted."
    }

    precondition {
      condition     = !local.create_backend_tls_certificate || var.backend_tls_secret_arn == null
      error_message = "backend_tls_secret_arn is set, but each task is also creating its own certificate. Set create_backend_tls_certificate = false to use your own."
    }

    precondition {
      condition     = !local.use_own_backend_tls_certificate || var.backend_tls_secret_arn != null
      error_message = "create_backend_tls_certificate is false, so backend TLS needs your own certificate: set backend_tls_secret_arn, or set enable_backend_tls = false to leave traffic to the container unencrypted."
    }
  }
}

# ECS Service
resource "aws_ecs_service" "main" {
  name            = local.service_name
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.main.arn
  # Use cluster_target_size as the desired count when in multi-member mode,
  # otherwise fall back to the user-specified desired_count
  desired_count = local.is_multi_member_cluster ? var.cluster_target_size : var.desired_count
  launch_type   = "FARGATE"

  network_configuration {
    subnets          = local.subnet_ids
    security_groups  = [aws_security_group.ecs_tasks.id]
    assign_public_ip = var.assign_public_ip
  }

  # Without this the ALB health check gets no startup tolerance; only the
  # container health check has a start period
  health_check_grace_period_seconds = var.health_check_grace_period

  load_balancer {
    target_group_arn = aws_lb_target_group.main.arn
    container_name   = var.container_name
    container_port   = var.container_port
  }

  # Service discovery registration for multi-member cluster mode
  # This registers ECS tasks with AWS Cloud Map for DNS-based discovery
  # The container_name and container_port are REQUIRED for SRV records to work
  #
  # IMPORTANT: SRV records must advertise port 7626 (management port), NOT port 25520!
  # Pekko cluster bootstrap uses HTTP-based contact point discovery on the management port
  # to probe /bootstrap/seed-nodes. Only after the bootstrap phase does remoting on port
  # 25520 begin. The bootstrap phase MUST succeed first for the cluster to form.
  dynamic "service_registries" {
    for_each = local.is_multi_member_cluster ? [1] : []
    content {
      registry_arn   = aws_service_discovery_service.seed[0].arn
      container_name = var.container_name
      container_port = var.cluster_management_port
    }
  }

  # Ensure the ALB listeners are created before the service. With HTTPS on, the
  # HTTPS listener is the one that attaches the target group to the ALB.
  depends_on = [
    aws_lb_listener.http,
    aws_lb_listener.https,
    aws_iam_role_policy_attachment.ecs_task_execution_role_policy,
    aws_iam_role_policy.ecs_task_execution_secrets
  ]

  # Enable deployment circuit breaker for safer deployments
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  # Deployment configuration
  # For multi-member clusters, we need to be more careful with rolling updates
  # to maintain cluster quorum during deployments
  deployment_maximum_percent         = 200
  deployment_minimum_healthy_percent = local.is_multi_member_cluster ? 66 : 100

  # Propagate tags to tasks
  propagate_tags = "SERVICE"

  tags = merge(
    local.common_tags,
    {
      Name = local.service_name
    }
  )

  lifecycle {
    ignore_changes = [
      # Allow external changes to desired_count for auto-scaling
      desired_count
    ]
  }
}
