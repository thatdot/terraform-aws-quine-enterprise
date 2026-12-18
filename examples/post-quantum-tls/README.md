# Post-Quantum TLS Example

The [basic example](../basic/) plus HTTPS with post-quantum key exchange, for Quine Enterprise on AWS ECS Fargate.

Traffic recorded today can be decrypted later, once a quantum computer can break classical key exchange. This example protects the connection between clients and the load balancer against that, for clients that support hybrid ML-KEM key exchange. Most current browsers do.

## What Is Post-Quantum Here

| Part                        | Setting                                                         | Post-quantum?                             |
| --------------------------- | --------------------------------------------------------------- | ----------------------------------------- |
| Key exchange, client to ALB | Hybrid ML-KEM, with classical groups as the fallback            | Yes, for clients that offer hybrid ML-KEM |
| Protocol, client to ALB     | TLS 1.3 only                                                    | n/a                                       |
| Cipher, client to ALB       | AES-128-GCM, AES-256-GCM or ChaCha20; the load balancer chooses | n/a                                       |
| Certificate, client to ALB  | ECDSA P-384 (`EC_secp384r1`), issued by ACM                     | No                                        |
| ALB to the container        | HTTP inside the VPC                                             | No                                        |

- **The policy** is `ELBSecurityPolicy-TLS13-1-3-PQ-2025-09`.
- **Key exchange** is hybrid: ML-KEM combined with a classical curve. A client that offers a hybrid group, such as `X25519MLKEM768`, gets a post-quantum key exchange. A client that does not falls back to a classical group. It still connects, and gets no post-quantum protection.
- **Compatibility:** every TLS 1.3 client connects. A client limited to TLS 1.2 cannot. Use `ELBSecurityPolicy-TLS13-1-2-PQ-2025-09`, the module default, if you need those.
- **The certificate** stays classical, because a load balancer cannot serve a post-quantum (ML-DSA) certificate. A P-384 key is the CNSA 1.0 level.
- **Past the load balancer,** traffic to the container is plain HTTP inside the VPC. This example does not make a deployment CNSA 2.0 compliant.

## Choosing a Policy

This example favors the clients in use today: most get post-quantum key exchange with no setup. It is not a CNSA suite, because the load balancer may choose AES-128 and ML-KEM-768, which are below the CNSA levels.

| Policy                                                        | Key exchange offered                         | Ciphers                    | Use when                                                                   |
| ------------------------------------------------------------- | -------------------------------------------- | -------------------------- | -------------------------------------------------------------------------- |
| `ELBSecurityPolicy-TLS13-1-3-PQ-2025-09` (this example)       | Hybrid ML-KEM-768 and ML-KEM-1024, classical | AES-128, AES-256, ChaCha20 | You want post-quantum key exchange for most clients today                  |
| `ELBSecurityPolicy-TLS13-1-2-PQ-2025-09` (the module default) | As above                                     | AES-128, AES-256, ChaCha20 | You also need TLS 1.2 clients                                              |
| `ELBSecurityPolicy-TLS13-1-3-CNSA2-INTEROP1-FIPS-PQ-2026-07`  | ML-KEM-1024, or classical P-384              | AES-256 only               | Your clients offer ML-KEM-1024, and you need CNSA-approved algorithms only |

With the CNSA 2.0 policy, a client gets post-quantum key exchange only if it offers ML-KEM-1024 by itself. Most clients today offer the hybrid `X25519MLKEM768` instead: they fall back to classical P-384 and get no post-quantum protection. A client that offers neither ML-KEM-1024 nor P-384 cannot connect.

To change the policy, edit `ssl_policy` in `main.tf`. The listener is updated in place.

## CNSA Level

This example does not meet CNSA 1.0. It puts post-quantum key exchange for today's clients first.

| Hop                                              | CNSA level                                                                                                                        |
| ------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------- |
| Key exchange and cipher, client to load balancer | Below CNSA 1.0: the policy allows AES-128 and X25519. A client can still ask for the CNSA-level `SecP384r1MLKEM1024` with AES-256 |
| Certificate                                      | CNSA 1.0: ECDSA P-384                                                                                                             |
| Load balancer to container                       | Not encrypted: HTTP inside the VPC                                                                                                |

For CNSA 1.0 or better between clients and the load balancer, set `ssl_policy` to `ELBSecurityPolicy-TLS13-1-3-CNSA2-INTEROP1-FIPS-PQ-2026-07`. The hop to the container stays unencrypted either way.

See [CNSA Level](../../README.md#cnsa-level) in the module README for what each setting gives.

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
  | grep -E 'Negotiated TLS1.3 group|Peer signature type|Cipher is|Server public key'
```

Expected:

```
Peer signature type: ecdsa_secp384r1_sha384
Negotiated TLS1.3 group: X25519MLKEM768
New, TLSv1.3, Cipher is TLS_AES_128_GCM_SHA256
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
