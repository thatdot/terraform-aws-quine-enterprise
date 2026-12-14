# Post-Quantum TLS Example

HTTPS under a CNSA 2.0 policy with post-quantum key exchange, for Quine Enterprise on AWS ECS Fargate. These are the module's defaults: this example is the [basic example](../basic/) with the TLS policy spelled out, and it explains what the policy protects and how to choose a different one.

Traffic recorded today can be decrypted later, once a quantum computer can break classical key exchange. This example protects the connection between clients and the load balancer against that, for clients that support ML-KEM-1024.

## What Is Post-Quantum Here

| Part                        | Setting                                           | Post-quantum?                           |
| --------------------------- | ------------------------------------------------- | --------------------------------------- |
| Key exchange, client to ALB | ML-KEM-1024, with classical P-384 as the fallback | Yes, for clients that offer ML-KEM-1024 |
| Protocol, client to ALB     | TLS 1.3 only                                      | n/a                                     |
| Cipher, client to ALB       | AES-256-GCM with SHA-384 only                     | n/a                                     |
| Certificate, client to ALB  | ECDSA P-384 (`EC_secp384r1`), issued by ACM       | No                                      |
| ALB to the container        | HTTP inside the VPC                               | No                                      |

- **The policy** is `ELBSecurityPolicy-TLS13-1-3-CNSA2-INTEROP1-FIPS-PQ-2026-07`, the load balancer's CNSA 2.0 policy. It uses FIPS-validated cryptography.
- **Key exchange:** a client that offers ML-KEM-1024 gets a post-quantum key exchange. A client that does not falls back to classical P-384, the CNSA 1.0 level, and gets no post-quantum protection. Most clients today offer the hybrid `X25519MLKEM768` instead of ML-KEM-1024, so they take the fallback.
- **Compatibility:** a client must support TLS 1.3, AES-256-GCM, and either ML-KEM-1024 or P-384. A client that offers only X25519 cannot connect.
- **The certificate** stays classical, because a load balancer cannot serve a post-quantum (ML-DSA) certificate. A P-384 key is the CNSA 1.0 level.

## Choosing a Policy

This example favors compliance: every connection uses CNSA-approved algorithms. The cost is that common clients take the classical fallback until they support ML-KEM-1024.

| Policy                                                                                              | Key exchange offered                         | Ciphers                    | Use when                                                       |
| --------------------------------------------------------------------------------------------------- | -------------------------------------------- | -------------------------- | -------------------------------------------------------------- |
| `ELBSecurityPolicy-TLS13-1-3-CNSA2-INTEROP1-FIPS-PQ-2026-07` (this example, and the module default) | ML-KEM-1024, or classical P-384              | AES-256 only               | You need CNSA-approved algorithms only, on the way to CNSA 2.0 |
| `ELBSecurityPolicy-TLS13-1-3-PQ-2025-09`                                                            | Hybrid ML-KEM-768 and ML-KEM-1024, classical | AES-128, AES-256, ChaCha20 | You want post-quantum key exchange for most clients today      |
| `ELBSecurityPolicy-TLS13-1-2-PQ-2025-09`                                                            | As above                                     | AES-128, AES-256, ChaCha20 | You also need TLS 1.2 clients                                  |

With the hybrid policies, clients that offer `X25519MLKEM768` get post-quantum key exchange with no setup, but the load balancer may choose AES-128 and ML-KEM-768, which are below the CNSA levels.

To change the policy, edit `ssl_policy` in `main.tf`; the hybrid opt-in is there as a comment. The listener is updated in place.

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
openssl s_client -connect quine-enterprise.example.com:443 -groups MLKEM1024 </dev/null 2>/dev/null \
  | grep -E 'Negotiated TLS1.3 group|Peer Temp Key|Peer signature type|Cipher is|Server public key'
```

Expected:

```
Peer signature type: ecdsa_secp384r1_sha384
Negotiated TLS1.3 group: MLKEM1024
New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384
Server public key is 384 bit
```

Without `-groups MLKEM1024`, OpenSSL takes the classical fallback, and the output shows `Peer Temp Key: ECDH, secp384r1, 384 bits` in place of the group line.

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
- ACM certificate with an ECDSA P-384 key, and Route53 records for validation and for your domain
- Security groups for ALB and ECS tasks
- CloudWatch log group
- IAM roles for task execution

## Outputs

| Name                 | Description                    |
| -------------------- | ------------------------------ |
| url                  | URL to access Quine Enterprise |
| certificate_arn      | ACM certificate ARN            |
| alb_dns_name         | ALB DNS name                   |
| ecs_cluster_name     | ECS cluster name               |
| ecs_service_name     | ECS service name               |
| cloudwatch_log_group | CloudWatch log group name      |

## Next Steps

See the [complete example](../complete/) for custom VPCs and advanced configuration.
