# -----------------------------------------------------------------------------
# Post-Quantum TLS Example - Quine Enterprise on ECS Fargate
# -----------------------------------------------------------------------------
# This example is the basic deployment plus HTTPS that is hardened against
# "record now, decrypt later" attacks, for clients that offer ML-KEM-1024:
# - A CNSA 2.0 listener policy: TLS 1.3 only, AES-256, and post-quantum key
#   exchange (ML-KEM-1024)
# - An ECDSA P-384 certificate, issued by ACM and validated through Route53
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
# ACM Certificate (ECDSA P-384)
# -----------------------------------------------------------------------------
# ACM issues RSA 2048 unless told otherwise. A load balancer cannot serve a
# post-quantum (ML-DSA) certificate, so P-384 is the strongest option here.

resource "aws_acm_certificate" "this" {
  domain_name       = var.domain_name
  validation_method = "DNS"
  key_algorithm     = "EC_secp384r1"

  lifecycle {
    create_before_destroy = true
  }
}

# Route53 records for ACM certificate DNS validation
resource "aws_route53_record" "cert_validation" {
  for_each = {
    for dvo in aws_acm_certificate.this.domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      record = dvo.resource_record_value
      type   = dvo.resource_record_type
    }
  }

  allow_overwrite = true
  name            = each.value.name
  records         = [each.value.record]
  ttl             = 60
  type            = each.value.type
  zone_id         = var.hosted_zone_id
}

# Wait for certificate validation to complete
resource "aws_acm_certificate_validation" "this" {
  certificate_arn         = aws_acm_certificate.this.arn
  validation_record_fqdns = [for record in aws_route53_record.cert_validation : record.fqdn]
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

  # HTTPS with the CNSA 2.0 policy: TLS 1.3 only, AES-256, and ML-KEM-1024 key
  # exchange with P-384 as the fallback. Port 80 redirects to 443.
  enable_https    = true
  certificate_arn = aws_acm_certificate_validation.this.certificate_arn
  ssl_policy      = "ELBSecurityPolicy-TLS13-1-3-CNSA2-INTEROP1-FIPS-PQ-2026-07"

  # All other values use the module defaults:
  # - Uses default VPC and subnets
  # - 2048 CPU units (2 vCPU)
  # - 4096 MB memory (4 GB)
  # - 1 task instance (single-member cluster)
}

# -----------------------------------------------------------------------------
# Route53 Alias Record for ALB
# -----------------------------------------------------------------------------

resource "aws_route53_record" "alb_alias" {
  zone_id = var.hosted_zone_id
  name    = var.domain_name
  type    = "A"

  alias {
    name                   = module.quine_enterprise.alb_dns_name
    zone_id                = module.quine_enterprise.alb_zone_id
    evaluate_target_health = true
  }
}
