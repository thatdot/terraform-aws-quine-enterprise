# -----------------------------------------------------------------------------
# Basic Example - Quine Enterprise on ECS Fargate
# -----------------------------------------------------------------------------
# This example demonstrates the simplest deployment of Quine Enterprise using
# the module with minimal configuration. It uses the default VPC and the module defaults,
# which serve HTTPS under a CNSA 2.0 policy with a certificate the module issues.
#
# Usage:
#   terraform init
#   terraform plan
#   terraform apply
#
# After deployment, access Quine Enterprise at the URL shown in the outputs.
# -----------------------------------------------------------------------------

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

# Configure the AWS provider
# The module consumer is responsible for provider configuration
provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Example   = "basic"
      ManagedBy = "Terraform"
    }
  }
}

# Deploy Quine Enterprise using the module
module "quine_enterprise" {
  source = "../../"

  # Required: Project name for resource naming
  project_name = "quine-enterprise-basic"

  # Required: Container image - must be provided by the user
  container_image = var.container_image

  # License: the key is injected by ECS from Secrets Manager and is never
  # stored in plain text
  license_key_secret_arn = var.license_key_secret_arn

  # Additional JVM options (non-secret settings only)
  java_opts = var.java_opts

  # Required: who may reach the load balancer
  alb_ingress_cidr_blocks = var.alb_ingress_cidr_blocks

  # Required for HTTPS, which is on by default: the module issues a certificate
  # for this domain and points it at the load balancer
  domain_name    = var.domain_name
  hosted_zone_id = var.hosted_zone_id

  # Optional: Environment tag (defaults to "dev")
  environment = "dev"

  # All other values use sensible defaults:
  # - Uses default VPC and subnets
  # - HTTPS with a CNSA 2.0 policy; HTTP redirects to it
  # - 2048 CPU units (2 vCPU)
  # - 4096 MB memory (4 GB)
  # - 1 task instance (single-member cluster)
}
