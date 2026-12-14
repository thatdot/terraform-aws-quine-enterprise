# -----------------------------------------------------------------------------
# Post-Quantum TLS Example - Quine Enterprise on ECS Fargate
# -----------------------------------------------------------------------------
# This example is the basic deployment plus HTTPS that is hardened against
# "record now, decrypt later" attacks, for clients that offer ML-KEM-1024:
# - A CNSA 2.0 listener policy: TLS 1.3 only, AES-256, and post-quantum key
#   exchange (ML-KEM-1024)
# - An ECDSA P-384 certificate, issued by the module and validated through Route53
#
# These are the module's defaults. This example spells the policy out, and shows
# how to opt in to the hybrid policy for clients that need it.
#
# It covers the connection from clients to the load balancer. See README.md
# for what is and is not post-quantum.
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
      Example   = "post-quantum-tls"
      ManagedBy = "Terraform"
    }
  }
}

# -----------------------------------------------------------------------------
# Module Deployment
# -----------------------------------------------------------------------------

module "quine_enterprise" {
  source = "../../"

  # Required: Project name for resource naming
  project_name = "quine-enterprise-pq-tls"

  # Required: Container image - must be provided by the user
  container_image = var.container_image

  # Required: Quine Enterprise license. The key is injected by ECS from Secrets
  # Manager and is never stored in plain text.
  license_key_secret_arn = var.license_key_secret_arn

  # Additional JVM options (non-secret settings only)
  java_opts = var.java_opts

  # HTTPS is on by default. The module issues an ECDSA P-384 certificate for
  # this domain and points the domain at the load balancer.
  domain_name    = var.domain_name
  hosted_zone_id = var.hosted_zone_id

  # The CNSA 2.0 policy, which is also the module default: TLS 1.3 only, AES-256
  # only, and ML-KEM-1024 key exchange with P-384 as the fallback.
  ssl_policy = "ELBSecurityPolicy-TLS13-1-3-CNSA2-INTEROP1-FIPS-PQ-2026-07"

  # Clients that offer only X25519, or only TLS 1.2, cannot connect under the
  # policy above. To accept them, opt in to the hybrid post-quantum policy:
  # ssl_policy = "ELBSecurityPolicy-TLS13-1-2-PQ-2025-09"

  # All other values use the module defaults:
  # - Uses default VPC and subnets
  # - 2048 CPU units (2 vCPU)
  # - 4096 MB memory (4 GB)
  # - 1 task instance (single-member cluster)
}
