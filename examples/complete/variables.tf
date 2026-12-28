# -----------------------------------------------------------------------------
# Variables for Complete Example
# -----------------------------------------------------------------------------
# These variables allow full customization of the Quine Enterprise deployment.
# Copy terraform.tfvars.example to terraform.tfvars and customize.
# -----------------------------------------------------------------------------

# -----------------------------------------------------------------------------
# AWS Configuration
# -----------------------------------------------------------------------------

variable "aws_region" {
  description = "AWS region for deployment"
  type        = string
  default     = "us-west-2"
}

# -----------------------------------------------------------------------------
# Project Configuration
# -----------------------------------------------------------------------------

variable "project_name" {
  description = "Project name for resource naming"
  type        = string
}

variable "environment" {
  description = "Environment name (dev, staging, prod)"
  type        = string
  default     = "prod"
}

variable "tags" {
  description = "Additional tags for all resources"
  type        = map(string)
  default     = {}
}

# -----------------------------------------------------------------------------
# Network Configuration
# -----------------------------------------------------------------------------

variable "vpc_id" {
  description = "VPC ID (if not using vpc_name lookup)"
  type        = string
  default     = null
}

variable "vpc_name" {
  description = "VPC name tag to look up (alternative to vpc_id)"
  type        = string
  default     = null
}

variable "subnet_ids" {
  description = "Subnet IDs (if not using subnet_tag_filter lookup)"
  type        = list(string)
  default     = null
}

variable "subnet_tag_filter" {
  description = "Subnet name tag filter for lookup (e.g., '*-public-*')"
  type        = string
  default     = null
}

variable "assign_public_ip" {
  description = "Assign public IP to ECS tasks"
  type        = bool
  default     = true
}

# -----------------------------------------------------------------------------
# ECS Cluster Configuration
# -----------------------------------------------------------------------------

variable "cluster_name" {
  description = "ECS cluster name"
  type        = string
  default     = null
}

variable "enable_container_insights" {
  description = "Enable CloudWatch Container Insights"
  type        = bool
  default     = true
}

# -----------------------------------------------------------------------------
# ECS Service Configuration
# -----------------------------------------------------------------------------

variable "service_name" {
  description = "ECS service name"
  type        = string
  default     = null
}

variable "desired_count" {
  description = "Number of ECS tasks"
  type        = number
  default     = 1
}

# -----------------------------------------------------------------------------
# Container Configuration
# -----------------------------------------------------------------------------

variable "container_name" {
  description = "Container name"
  type        = string
  default     = "quine-enterprise"
}

variable "container_image" {
  description = "Docker image to run in the ECS task. This is required and must be provided by the user."
  type        = string
}

variable "container_port" {
  description = "Container port"
  type        = number
  default     = 8080
}

variable "container_cpu" {
  description = "CPU units"
  type        = number
  default     = 4096
}

variable "container_memory" {
  description = "Memory in MB"
  type        = number
  default     = 8192
}

# -----------------------------------------------------------------------------
# Quine Enterprise Configuration
# -----------------------------------------------------------------------------

variable "license_key_secret_arn" {
  description = "ARN of the AWS Secrets Manager secret that holds the Quine Enterprise license key. Create it outside Terraform so the key never enters Terraform variables or state."
  type        = string
}

variable "java_opts" {
  description = "Additional JVM options for Quine Enterprise (plain text, logged at startup: no secrets)."
  type        = string
  default     = ""
}

variable "container_secrets" {
  description = "Secrets from SSM/Secrets Manager"
  type = list(object({
    name      = string
    valueFrom = string
  }))
  default = []
}

# -----------------------------------------------------------------------------
# Load Balancer Configuration
# -----------------------------------------------------------------------------

variable "internal_alb" {
  description = "Internal ALB (not internet-facing)"
  type        = bool
  default     = false
}

variable "health_check_path" {
  description = "Health check path"
  type        = string
  default     = null # use the module default
}

variable "health_check_interval" {
  description = "Health check interval (seconds)"
  type        = number
  default     = 30
}

variable "enable_deletion_protection" {
  description = "Enable ALB deletion protection"
  type        = bool
  default     = false
}

# -----------------------------------------------------------------------------
# HTTPS Configuration
# -----------------------------------------------------------------------------

variable "enable_https" {
  description = "Serve HTTPS (on by default). Requires either domain_name + hosted_zone_id, or certificate_arn"
  type        = bool
  default     = true
}

variable "certificate_arn" {
  description = "ARN of an existing ACM certificate. If not provided, the module issues an ECDSA P-384 certificate for domain_name"
  type        = string
  default     = null
}

variable "ssl_policy" {
  description = "TLS security policy for HTTPS. The default is a CNSA 2.0 policy; set ELBSecurityPolicy-TLS13-1-2-PQ-2025-09 if clients need TLS 1.2 or offer only X25519"
  type        = string
  default     = "ELBSecurityPolicy-TLS13-1-3-CNSA2-INTEROP1-FIPS-PQ-2026-07"
}

variable "domain_name" {
  description = "Domain name for the deployment (e.g., quine-enterprise.example.com). Required unless certificate_arn is provided or enable_https is false"
  type        = string
  default     = null
}

variable "hosted_zone_id" {
  description = "Route53 hosted zone ID where the domain is managed. Required with domain_name unless certificate_arn is provided"
  type        = string
  default     = null
}

# -----------------------------------------------------------------------------
# Logging Configuration
# -----------------------------------------------------------------------------

variable "log_retention_days" {
  description = "CloudWatch log retention (days)"
  type        = number
  default     = 30
}

# -----------------------------------------------------------------------------
# Security Configuration
# -----------------------------------------------------------------------------

variable "alb_ingress_cidr_blocks" {
  description = "IPv4 CIDR blocks allowed to reach the ALB. This is required and has no default: say who may connect. [\"0.0.0.0/0\"] opens the ALB to the internet."
  type        = list(string)
}

variable "additional_task_role_policy_arns" {
  description = "Additional IAM policies for task role"
  type        = list(string)
  default     = []
}

variable "additional_execution_role_policy_arns" {
  description = "Additional IAM policies for execution role"
  type        = list(string)
  default     = []
}
