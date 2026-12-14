# Post-Quantum TLS Example

The [basic example](../basic/) plus HTTPS with post-quantum key exchange, for Quine Enterprise on AWS ECS Fargate.

Traffic recorded today can be decrypted later, once a quantum computer can break classical key exchange. This example protects the connection between clients and the load balancer against that.

## What Is Post-Quantum Here

| Part                        | Setting                                                 | Post-quantum? |
| --------------------------- | ------------------------------------------------------- | ------------- |
| Key exchange, client to ALB | `ELBSecurityPolicy-TLS13-1-3-PQ-2025-09`: hybrid ML-KEM | Yes           |
| Protocol, client to ALB     | TLS 1.3 only                                            | n/a           |
| Certificate, client to ALB  | ECDSA P-384 (`EC_secp384r1`), issued by ACM             | No            |
| ALB to the container        | HTTP inside the VPC                                     | No            |

- **Key exchange** is hybrid: the load balancer offers ML-KEM combined with a classical curve. A client that supports it gets a post-quantum key exchange. A client that does not falls back to a classical one and still connects.
- **The certificate** stays classical, because a load balancer cannot serve a post-quantum (ML-DSA) certificate. P-384 meets CNSA 1.0.
- **TLS 1.3 only:** clients limited to TLS 1.2 cannot connect. Use `ELBSecurityPolicy-TLS13-1-2-PQ-2025-09`, the module default, if you need them.
- **FIPS:** use `ELBSecurityPolicy-TLS13-1-3-FIPS-PQ-2025-09` if you require FIPS endpoints.

## Prerequisites

- AWS CLI configured with credentials
- Terraform >= 1.5.0
- Default VPC in the target region
- A public Route53 hosted zone for your domain
- Quine Enterprise container image (from your registry or ECR)
- Quine Enterprise license key stored in AWS Secrets Manager (see [License Key](../../README.md#license-key)); you pass the secret's ARN as `license_key_secret_arn`

## Usage

1. Create `terraform.tfvars`:

```hcl
container_image        = "your-registry/quine-enterprise:latest"
license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
domain_name            = "quine-enterprise.example.com"
hosted_zone_id         = "Z0123456789ABCDEFGHIJ"
```

To find your hosted zone ID:

```bash
aws route53 list-hosted-zones --query "HostedZones[?Name=='example.com.'].Id" --output text
```

2. Deploy:

```bash
terraform init
terraform plan
terraform apply
```

3. Access Quine Enterprise at `https://quine-enterprise.example.com`

## Verify the Key Exchange

With OpenSSL 3.5 or later:

```bash
openssl s_client -connect quine-enterprise.example.com:443 -groups X25519MLKEM768 </dev/null 2>/dev/null \
  | grep -E 'Negotiated TLS1.3 group|Peer signature type|Server public key'
```

Expected:

```
Peer signature type: ecdsa_secp384r1_sha384
Negotiated TLS1.3 group: X25519MLKEM768
Server public key is 384 bit
```

A TLS 1.2 connection is refused:

```bash
openssl s_client -connect quine-enterprise.example.com:443 -tls1_2 </dev/null
```

## Cleanup

```bash
terraform destroy
```

## What Gets Created

- ECS Fargate cluster with Container Insights
- ECS service running 1 Quine Enterprise container (2 vCPU, 4 GB)
- Internet-facing Application Load Balancer: HTTPS on 443, and HTTP on 80 redirecting to it
- ACM certificate with an ECDSA P-384 key, and its Route53 validation record
- Route53 alias record for your domain
- Security groups for ALB and ECS tasks
- CloudWatch log group
- IAM roles for task execution

## Outputs

| Name                 | Description                         |
| -------------------- | ----------------------------------- |
| url                  | URL to access Quine Enterprise      |
| ssl_policy           | TLS security policy on the listener |
| certificate_arn      | ACM certificate ARN                 |
| alb_dns_name         | ALB DNS name                        |
| ecs_cluster_name     | ECS cluster name                    |
| ecs_service_name     | ECS service name                    |
| cloudwatch_log_group | CloudWatch log group name           |

## Next Steps

See the [complete example](../complete/) for custom VPCs and advanced configuration.
