# Basic Example

Simplest deployment of Quine Enterprise on AWS ECS Fargate with minimal configuration.

## Prerequisites

- AWS CLI configured with credentials
- Terraform >= 1.5.0
- Default VPC in the target region
- A public Route53 hosted zone for your domain
- Quine Enterprise container image (from your registry or ECR)
- Quine Enterprise license key stored in AWS Secrets Manager (see [License Key](../../README.md#license-key)); you pass the secret's ARN as `license_key_secret_arn`

## Quick Start

1. Copy the example tfvars file:

```bash
cp terraform.tfvars.example terraform.tfvars
```

2. Edit `terraform.tfvars` with your required values:

```hcl
# Container image (required)
container_image = "your-registry/quine-enterprise:2.2.3"

# ARN of the Secrets Manager secret holding your license key (required)
license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
domain_name            = "quine-enterprise.example.com"
hosted_zone_id         = "Z0123456789ABCDEFGHIJ"

# CIDR blocks allowed to reach the load balancer (required).
# ["0.0.0.0/0"] opens it to the internet
alb_ingress_cidr_blocks = ["203.0.113.0/24"]
```

3. Deploy:

```bash
terraform init
terraform plan
terraform apply
```

4. Access Quine Enterprise at the URL shown in outputs:

```bash
terraform output url
```

## Cleanup

```bash
terraform destroy
```

## What Gets Created

- ECS Fargate cluster with Container Insights
- ECS service running 1 Quine Enterprise container (2 vCPU, 4 GB)
- Internet-facing Application Load Balancer: HTTPS on 443 under a CNSA 2.0 policy, and HTTP on 80 redirecting to it
- ACM certificate with an ECDSA P-384 key, and Route53 records for validation and for your domain
- Security groups for ALB and ECS tasks
- CloudWatch log group
- IAM roles for task execution

## Outputs

| Name                 | Description                      |
| -------------------- | -------------------------------- |
| url                  | URL to access Quine Enterprise   |
| alb_dns_name         | ALB DNS name                     |
| ecs_cluster_name     | ECS cluster name                 |
| ecs_service_name     | ECS service name                 |
| cloudwatch_log_group | CloudWatch log group name        |

## CNSA Level

This example uses the module's defaults: CNSA 1.0 algorithms on every hop, and CNSA 2.0 key exchange (ML-KEM-1024) between clients and the load balancer for clients that offer it.

See [CNSA Level](../../README.md#cnsa-level) in the module README for each hop, the limits, and the settings that lower the level.

## Next Steps

See the [complete example](../complete/) for custom VPCs, your own certificate, and advanced configuration.
