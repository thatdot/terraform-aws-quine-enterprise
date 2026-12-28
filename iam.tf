# -----------------------------------------------------------------------------
# IAM Roles and Policies
# -----------------------------------------------------------------------------
# This file defines IAM roles for ECS task execution and task runtime.
# - Execution Role: Used by ECS to pull images and write logs
# - Task Role: Used by the container to access AWS services
# -----------------------------------------------------------------------------

# -----------------------------------------------------------------------------
# ECS Task Execution Role
# -----------------------------------------------------------------------------
# This role grants ECS the permissions to:
# - Pull container images from ECR
# - Write logs to CloudWatch
# - Retrieve secrets from Secrets Manager or SSM Parameter Store

resource "aws_iam_role" "ecs_task_execution_role" {
  name = "${var.project_name}-ecs-execution-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
      }
    ]
  })

  tags = merge(
    local.common_tags,
    {
      Name = "${var.project_name}-ecs-execution-role"
    }
  )
}

# Attach the AWS managed policy for ECS task execution
resource "aws_iam_role_policy_attachment" "ecs_task_execution_role_policy" {
  role       = aws_iam_role.ecs_task_execution_role.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Attach additional execution role policies if provided
resource "aws_iam_role_policy_attachment" "ecs_task_execution_role_additional" {
  for_each = toset(var.additional_execution_role_policy_arns)

  role       = aws_iam_role.ecs_task_execution_role.name
  policy_arn = each.value
}

# Policy for reading container secrets (license key and container_secrets)
resource "aws_iam_role_policy" "ecs_task_execution_secrets" {
  name = "${var.project_name}-ecs-execution-secrets"
  role = aws_iam_role.ecs_task_execution_role.id

  # kms:Decrypt is granted only for the keys in secrets_kms_key_arns, and only
  # through Secrets Manager and SSM. Secrets under the AWS managed keys need no
  # grant here.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Effect = "Allow"
          Action = [
            "secretsmanager:GetSecretValue",
            "ssm:GetParameters"
          ]
          Resource = local.container_secret_arns
        }
      ],
      length(var.secrets_kms_key_arns) == 0 ? [] : [
        {
          Effect   = "Allow"
          Action   = ["kms:Decrypt"]
          Resource = var.secrets_kms_key_arns
          Condition = {
            StringEquals = {
              "kms:ViaService" = [
                "secretsmanager.${local.aws_region}.amazonaws.com",
                "ssm.${local.aws_region}.amazonaws.com"
              ]
            }
          }
        }
      ]
    )
  })
}

# -----------------------------------------------------------------------------
# ECS Task Role
# -----------------------------------------------------------------------------
# This role is assumed by the container itself and grants permissions
# for the application to interact with AWS services.

resource "aws_iam_role" "ecs_task_role" {
  name = "${var.project_name}-ecs-task-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
      }
    ]
  })

  tags = merge(
    local.common_tags,
    {
      Name = "${var.project_name}-ecs-task-role"
    }
  )
}

# Base policy for task role - CloudWatch logs
resource "aws_iam_role_policy" "ecs_task_role_policy" {
  name = "${var.project_name}-ecs-task-policy"
  role = aws_iam_role.ecs_task_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "${aws_cloudwatch_log_group.ecs.arn}:*"
      }
    ]
  })
}

# Attach additional task role policies if provided
resource "aws_iam_role_policy_attachment" "ecs_task_role_additional" {
  for_each = toset(var.additional_task_role_policy_arns)

  role       = aws_iam_role.ecs_task_role.name
  policy_arn = each.value
}
