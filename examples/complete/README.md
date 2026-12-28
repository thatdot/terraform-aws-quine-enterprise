# Complete Example

Production-ready deployment of Quine Enterprise on AWS ECS Fargate with HTTPS and custom domain support.

## Prerequisites

- AWS CLI configured with credentials
- Terraform >= 1.5.0
- A public Route53 hosted zone for your domain, or an existing ACM certificate
- Quine Enterprise container image (from your registry or ECR)
- Quine Enterprise license key stored in AWS Secrets Manager (see [License Key](../../README.md#license-key)); you pass the secret's ARN as `license_key_secret_arn`

## Quick Start

1. Copy the example tfvars file:

```bash
cp terraform.tfvars.example terraform.tfvars
```

2. Edit `terraform.tfvars` with your required values:

```hcl
# Project configuration
project_name = "quine-enterprise-prod"

# Container image (required)
container_image = "your-registry/quine-enterprise:2.2.3"

# ARN of the Secrets Manager secret holding your license key (required)
license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

# HTTPS (on by default): the module issues a certificate for this domain
domain_name    = "quine-enterprise.example.com"
hosted_zone_id = "Z0123456789ABCDEFGHIJ"

# CIDR blocks allowed to reach the load balancer (required).
# ["0.0.0.0/0"] opens it to the internet
alb_ingress_cidr_blocks = ["203.0.113.0/24"]
```

To find your hosted zone ID:
```bash
aws route53 list-hosted-zones --query "HostedZones[?Name=='example.com.'].Id" --output text
```

3. Deploy:

```bash
terraform init
terraform plan
terraform apply
```

4. Access Quine Enterprise at `https://quine-enterprise.example.com`

## Configuration Options

See `terraform.tfvars.example` for all available options including:
- Custom VPC and subnet configuration
- Container CPU/memory allocation
- Environment variables and secrets
- ALB access restrictions

## HTTPS Options

HTTPS is on by default, under a CNSA 2.0 TLS policy.

**Option 1: Automatic (Recommended)** - Provide `domain_name` + `hosted_zone_id` and the module issues an ECDSA P-384 ACM certificate and creates the Route53 records.

**Option 2: Bring Your Own Certificate** - Provide `certificate_arn` for an existing ACM certificate.

**TLS policy** - Clients that offer only X25519, or only TLS 1.2, cannot connect under the default policy. Set `ssl_policy = "ELBSecurityPolicy-TLS13-1-2-PQ-2025-09"` for those.

## CNSA Level

With its default settings, this example uses CNSA 1.0 algorithms on every hop: between clients and the load balancer, from the load balancer to the containers and between its 3 cluster members. Clients that offer ML-KEM-1024 get CNSA 2.0 key exchange.

If you pass your own certificate, its key decides the level of the certificate: CNSA 1.0 needs ECDSA P-384, or RSA 3072 or larger.

See [CNSA Level](../../README.md#cnsa-level) in the module README for each hop, the limits, and the settings that lower the level.

## Cleanup

```bash
terraform destroy
```

Note: If you enabled `enable_deletion_protection = true`, disable it first via AWS Console or set to `false` and apply.

## What Gets Created

- ECS Fargate cluster with Container Insights
- ECS service running 1 Quine Enterprise container (4 vCPU, 8 GB)
- Internet-facing ALB with HTTPS
- ACM certificate (if using automatic option)
- Route53 alias record for custom domain
- Security groups, CloudWatch logs, IAM roles

## Outputs

| Name                 | Description                    |
| -------------------- | ------------------------------ |
| url                  | URL to access Quine Enterprise |
| certificate_arn      | ACM certificate ARN            |
| alb_dns_name         | ALB DNS name                   |
| ecs_cluster_name     | ECS cluster name               |
| ecs_service_name     | ECS service name               |
| cloudwatch_log_group | CloudWatch log group           |
