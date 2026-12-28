# -----------------------------------------------------------------------------
# Variables for Basic Example
# -----------------------------------------------------------------------------
# These variables allow customization of the Quine Enterprise deployment.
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
# Container Configuration
# -----------------------------------------------------------------------------

variable "container_image" {
  description = "Docker image to run in the ECS task. This is required and must be provided by the user."
  type        = string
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

# -----------------------------------------------------------------------------
# HTTPS Configuration
# -----------------------------------------------------------------------------

variable "domain_name" {
  description = "Domain name for Quine Enterprise (e.g., 'quine-enterprise.example.com'). The module issues the certificate and creates the DNS record for it."
  type        = string
}

variable "hosted_zone_id" {
  description = "ID of the public Route53 hosted zone that serves domain_name."
  type        = string
}

# -----------------------------------------------------------------------------
# Security Configuration
# -----------------------------------------------------------------------------

variable "alb_ingress_cidr_blocks" {
  description = "IPv4 CIDR blocks allowed to reach the ALB. This is required and has no default: say who may connect. [\"0.0.0.0/0\"] opens the ALB to the internet."
  type        = list(string)
}
