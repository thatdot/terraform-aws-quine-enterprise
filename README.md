# Terraform AWS Quine Enterprise Module

[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

Terraform module to deploy Quine Enterprise on AWS ECS Fargate with an Application Load Balancer.

## Features

- **ECS Fargate** - Serverless container orchestration (no EC2 instances to manage)
- **Application Load Balancer** - HTTPS traffic distribution with health checks; HTTP redirects to HTTPS
- **Auto-discovery** - Automatically uses default VPC if none specified
- **HTTPS by Default** - A TLS policy from the CNSA 2.0 family (TLS 1.3, AES-256, ML-KEM-1024 key exchange with P-384 as the fallback), and an ECDSA P-384 ACM certificate the module issues for your domain
- **Encrypted to the Container** - HTTPS from the load balancer to the container as well, with a P-384 certificate that each task creates for itself, or with your own
- **CloudWatch Integration** - Container logs with configurable retention
- **Container Insights** - Optional detailed container metrics
- **Encrypted Cluster Traffic** - Mutual TLS between cluster members in multi-member mode, with a private CA the module creates, or with your own certificates
- **IAM Least Privilege** - Separate execution and task roles with minimal permissions
- **Secrets Management** - Native integration with AWS Secrets Manager and SSM Parameter Store
- **Production Ready** - Deployment circuit breaker, deletion protection, and proper tagging

## Architecture

```
                    Internet
                        |
                        v
              +-------------------+
              |        ALB        |
              | (Security Group)  |
              +-------------------+
                        |
                        v
              +-------------------+
              |    ECS Service    |
              | (Security Group)  |
              |                   |
              |  +-------------+  |
              |  | Quine Task  |  |
              |  +-------------+  |
              +-------------------+
                        |
                        v
              +-------------------+
              | CloudWatch Logs   |
              +-------------------+
```

## Quick Start

### Minimal Configuration

```hcl
module "quine_enterprise" {
  source = "github.com/thatdot/terraform-aws-quine-enterprise?ref=v3.0.0"

  project_name    = "my-quine-enterprise"
  container_image = "your-registry/quine-enterprise:2.2.3"  # Required

  # License key, read from AWS Secrets Manager (see "License Key" below)
  license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

  # Required: who may reach the load balancer. This range is a placeholder: use
  # your own, or ["0.0.0.0/0"] to open it to the internet
  alb_ingress_cidr_blocks = ["203.0.113.0/24"]

  # HTTPS is on by default: the module issues a certificate for this domain
  domain_name    = "quine-enterprise.example.com"
  hosted_zone_id = "Z0123456789ABCDEFGHIJ"
}

output "url" {
  value = module.quine_enterprise.alb_url
}
```

### Production Configuration

```hcl
module "quine_enterprise" {
  source = "github.com/thatdot/terraform-aws-quine-enterprise?ref=v3.0.0"

  project_name    = "quine-enterprise-prod"
  environment     = "prod"
  container_image = "your-registry/quine-enterprise:2.2.3"  # Required

  license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

  # Required: who may reach the load balancer. This range is a placeholder: use
  # your own, or ["0.0.0.0/0"] to open it to the internet
  alb_ingress_cidr_blocks = ["203.0.113.0/24"]

  # Custom VPC
  vpc_id     = "vpc-0123456789abcdef0"
  subnet_ids = ["subnet-111", "subnet-222"]

  # Container sizing
  container_cpu    = 4096
  container_memory = 8192
  desired_count    = 2

  # HTTPS (on by default)
  domain_name    = "quine-enterprise.example.com"
  hosted_zone_id = "Z0123456789ABCDEFGHIJ"

  # Production settings
  enable_deletion_protection = true
  log_retention_days         = 30

  tags = {
    Team = "platform"
  }
}
```

## License Key

Quine Enterprise needs a license key to start. Keep it in AWS Secrets Manager and give the module the secret's ARN (the complete ARN, including the random suffix Secrets Manager adds to the name):

```bash
aws secretsmanager create-secret \
  --name quine-enterprise/license-key \
  --secret-string "$QUINE_LICENSE_KEY" \
  --query ARN --output text
```

```hcl
module "quine_enterprise" {
  # ...
  license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

  domain_name    = "quine-enterprise.example.com"
  hosted_zone_id = "Z0123456789ABCDEFGHIJ"
}
```

Store the key as a plain string, as the command above does. If you keep it inside a JSON secret (the AWS console's key/value editor creates one), append `:<json-key>::` to the ARN, where `<json-key>` is the name of the JSON field holding the key (for example `...license-key-AbCdEf:license::`), so only that value is injected.

ECS reads the secret when a task starts and passes it to the container as the `CONFIG_FORCE_quine_license__key` environment variable, which Quine Enterprise reads as its `quine.license-key` setting. The module grants the task execution role read access to that one secret. The key does not appear in the task definition or in the container logs, and it stays out of Terraform state as long as the secret's value is set outside Terraform (as above).

Two things follow from ECS fetching the secret at task start:

- The task's subnets need a route to Secrets Manager (or SSM): a NAT gateway, a public IP, or a `secretsmanager`/`ssm` VPC interface endpoint.
- Changing the secret's value does not restart running tasks. After rotating the key, run `aws ecs update-service --cluster <cluster> --service <service> --force-new-deployment`.

**Do not pass the license key through `java_opts` or `container_environment`.** Both are stored in plain text in the ECS task definition, and the JVM prints the full `JDK_JAVA_OPTIONS` value to the log every time the container starts.

## CNSA Level

CNSA is the NSA's suite of approved algorithms. CNSA 1.0 is the classical set: P-384, SHA-384, AES-256, and RSA 3072 or larger. CNSA 2.0 adds the post-quantum algorithms ML-KEM-1024 and ML-DSA-87.

With its defaults, this module uses CNSA 1.0 algorithms on every hop, and CNSA 2.0 key exchange where the platform and the client support it:

| Hop                                              | Set by               | CNSA level with the defaults                                                                                                                                                                              |
| ------------------------------------------------ | -------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Client to load balancer: key exchange and cipher | `ssl_policy`         | CNSA 1.0 at minimum: TLS 1.3, AES-256-GCM and P-384 only. CNSA 2.0 key exchange (ML-KEM-1024) for clients that offer it                                                                                   |
| Client to load balancer: certificate             | `domain_name`        | CNSA 1.0: ECDSA P-384, issued by the module                                                                                                                                                               |
| Load balancer to container                       | `enable_backend_tls` | CNSA 1.0: TLS 1.3, AES-256-GCM, P-384 key exchange, and an ECDSA P-384 certificate. No post-quantum key exchange                                                                                          |
| Between cluster members                          | `enable_cluster_tls` | CNSA 1.0 key exchange, cipher and keys: TLS 1.3, AES-256-GCM, P-384 key exchange, and an RSA 3072 certificate from a P-384 CA. The JVM chooses the handshake signature hash. No post-quantum key exchange |

What keeps this from CNSA 2.0 throughout:

- A load balancer cannot serve an ML-DSA certificate, so the certificate stays classical.
- Most browsers today offer the hybrid `X25519MLKEM768` and not ML-KEM-1024. Under the default policy they connect with classical P-384.
- The Java runtime in the container has no post-quantum key exchange for TLS, so the hops behind the load balancer are classical.

Limits to know:

- AWS does not guarantee the algorithms a load balancer uses toward its targets. The container enforces them: it refuses anything but TLS 1.3, AES-256-GCM and P-384.
- A load balancer does not validate a target's certificate. The hop to the container is encrypted, not authenticated.
- The cluster management port (7626) is plain HTTP. It serves cluster discovery only, and the security group limits it to cluster members.

These settings lower the level:

| Setting                                                 | Effect                                                                                                                                                                                                             |
| ------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `ssl_policy = "ELBSecurityPolicy-TLS13-1-2-PQ-2025-09"` | Below CNSA 1.0 between clients and the load balancer: the policy also allows TLS 1.2, AES-128 and X25519. In return, clients that offer hybrid ML-KEM, which includes most browsers, get post-quantum key exchange |
| `create_certificate = false`                            | The level of the certificate is that of the one you pass: CNSA 1.0 needs ECDSA P-384, or RSA 3072 or larger                                                                                                        |
| `create_cluster_tls_certificates = false`               | The level of the cluster certificates is that of the ones you supply: CNSA 1.0 needs an RSA node key of 3072 bits or more, a CA key that is ECDSA P-384 or RSA 3072 or larger, and SHA-384 signatures              |
| `create_backend_tls_certificate = false`                | The level of the backend certificate is that of the one you supply: CNSA 1.0 needs ECDSA P-384, or RSA 3072 or larger, and a SHA-384 signature. Key exchange and cipher stay the same                              |
| `enable_backend_tls = false`                            | Traffic from the load balancer to the container is not encrypted                                                                                                                                                   |
| `enable_cluster_tls = false`                            | Traffic between cluster members is not encrypted                                                                                                                                                                   |
| `enable_https = false`                                  | No hop to or from the load balancer is encrypted                                                                                                                                                                   |

## Requirements

| Name      | Version       |
| --------- | ------------- |
| terraform | >= 1.5.0      |
| aws       | >= 5.0, < 6.0 |
| tls       | >= 4.0        |

The default health check uses the v2 API (`/api/v2/system/liveness`), so the container image must be Quine Enterprise 2.0.0 or later. The container health check runs under `bash` inside the container and needs no `curl` or `wget`, so it works with the minimal images as well as earlier ones.

## Providers

| Name | Version       |
| ---- | ------------- |
| aws  | >= 5.0, < 6.0 |
| tls  | >= 4.0        |

## Usage

See the [examples](./examples/) directory for complete usage examples:

- [Basic](./examples/basic/) - Minimal configuration using defaults
- [Complete](./examples/complete/) - Production setup with all options

## Inputs

### Required

| Name           | Description                                                              | Type     |
| -------------- | ------------------------------------------------------------------------ | -------- |
| `project_name` | Project name for resource naming (3-32 chars, alphanumeric with hyphens) | `string` |
| `license_key_secret_arn` | ARN of the Secrets Manager secret (or SSM parameter) holding the license key. See [License Key](#license-key) | `string` |
| `alb_ingress_cidr_blocks` | IPv4 CIDR blocks allowed to reach the load balancer. No default: `["0.0.0.0/0"]` opens it to the internet | `list(string)` |

### Environment

| Name          | Description                               | Type          | Default |
| ------------- | ----------------------------------------- | ------------- | ------- |
| `environment` | Environment name (2-16 lowercase letters) | `string`      | `"dev"` |
| `tags`        | Additional tags for all resources         | `map(string)` | `{}`    |

### Network

| Name               | Description                                  | Type           | Default |
| ------------------ | -------------------------------------------- | -------------- | ------- |
| `vpc_id`           | VPC ID (uses default VPC if null)            | `string`       | `null`  |
| `subnet_ids`       | Subnet IDs (min 2, uses VPC subnets if null) | `list(string)` | `null`  |
| `assign_public_ip` | Assign public IP to ECS tasks                | `bool`         | `true`  |

### ECS Cluster

| Name                        | Description                                             | Type     | Default |
| --------------------------- | ------------------------------------------------------- | -------- | ------- |
| `cluster_name`              | ECS cluster name (defaults to `{project_name}-cluster`) | `string` | `null`  |
| `enable_container_insights` | Enable CloudWatch Container Insights                    | `bool`   | `true`  |

### ECS Service

| Name            | Description                                                                          | Type     | Default |
| --------------- | ------------------------------------------------------------------------------------ | -------- | ------- |
| `service_name`  | ECS service name (defaults to `{project_name}-service`)                              | `string` | `null`  |
| `desired_count` | Number of ECS tasks (0-10). Ignored when `cluster_target_size > 1` (uses that instead) | `number` | `1`     |

### Container

| Name                    | Description                      | Type           | Default              |
| ----------------------- | -------------------------------- | -------------- | -------------------- |
| `container_name`        | Container name                   | `string`       | `"quine-enterprise"` |
| `container_image`       | Docker image (required)          | `string`       | n/a                  |
| `container_port`        | Container port                   | `number`       | `8080`               |
| `container_cpu`         | CPU units (256-16384)            | `number`       | `2048`               |
| `container_memory`      | Memory in MB                     | `number`       | `4096`               |
| `container_environment` | Environment variables (plain text) | `list(object)` | `[]`               |
| `container_secrets`     | Secrets from SSM/Secrets Manager | `list(object)` | `[]`                 |

### Load Balancer

| Name                               | Description                        | Type     | Default                    |
| ---------------------------------- | ---------------------------------- | -------- | -------------------------- |
| `internal_alb`                     | Internal ALB (not internet-facing) | `bool`   | `false`                    |
| `health_check_path`                | Health check path                  | `string` | `"/api/v2/system/liveness"` |
| `health_check_interval`            | Health check interval (seconds)    | `number` | `30`                       |
| `health_check_timeout`             | Health check timeout (seconds)     | `number` | `5`                        |
| `health_check_healthy_threshold`   | Healthy threshold                  | `number` | `2`                        |
| `health_check_unhealthy_threshold` | Unhealthy threshold                | `number` | `3`                        |
| `health_check_grace_period`        | Startup grace period (seconds)     | `number` | `60`                       |
| `deregistration_delay`             | Deregistration delay (seconds)     | `number` | `30`                       |
| `enable_deletion_protection`       | Enable ALB deletion protection     | `bool`   | `false`                    |

### HTTPS

HTTPS is on by default and needs a certificate: set `domain_name` and `hosted_zone_id`, or set `create_certificate = false` and `certificate_arn`.

The load balancer ends the client's HTTPS connection and opens its own HTTPS connection to the containers; see [Backend TLS](#backend-tls).

| Name              | Description                                                                                     | Type     | Default                                                        |
| ----------------- | ----------------------------------------------------------------------------------------------- | -------- | -------------------------------------------------------------- |
| `enable_https`    | Serve HTTPS and redirect HTTP to it. Set `false` for plain HTTP                                 | `bool`   | `true`                                                         |
| `domain_name`     | Domain name. The module issues an ECDSA P-384 ACM certificate for it and creates its DNS record | `string` | `null`                                                         |
| `hosted_zone_id`  | Public Route53 hosted zone that serves `domain_name`                                            | `string` | `null`                                                         |
| `create_certificate` | Issue the certificate for `domain_name`. Set `false` to use your own | `bool` | `true` |
| `certificate_arn` | Existing ACM certificate. Requires `create_certificate = false` | `string` | `null` |
| `enable_backend_tls` | Encrypt traffic from the load balancer to the containers; see [Backend TLS](#backend-tls) | `bool` | `true` |
| `create_backend_tls_certificate` | Let each task create its own backend certificate. Set `false` to use your own | `bool` | `true` |
| `backend_tls_secret_arn` | Existing Secrets Manager secret with your own backend certificate. Requires `create_backend_tls_certificate = false`; see [With Your Own Backend Certificate](#with-your-own-backend-certificate) | `string` | `null` |
| `ssl_policy`      | TLS security policy. The default is CNSA 2.0; see [TLS Policy](#tls-policy)                     | `string` | `"ELBSecurityPolicy-TLS13-1-3-CNSA2-INTEROP1-FIPS-PQ-2026-07"` |

#### TLS Policy

The default policy is TLS 1.3 only and AES-256 only, with ML-KEM-1024 post-quantum key exchange and classical P-384 as the fallback.

- A client that offers ML-KEM-1024 gets post-quantum key exchange. Other clients fall back to P-384.
- A client that supports neither, such as one that offers only X25519, or one limited to TLS 1.2, cannot connect.
- To accept those clients, opt in to the hybrid post-quantum policy: `ssl_policy = "ELBSecurityPolicy-TLS13-1-2-PQ-2025-09"`.


#### Backend TLS

With HTTPS on, traffic from the load balancer to the containers is HTTPS as well (`enable_backend_tls`).

- **Certificate:** by default, each task creates its own self-signed ECDSA P-384 certificate when it starts. The key stays inside the task: it is not in Secrets Manager and not in the Terraform state. A new task gets a new one. It is also the JVM's default key store (`javax.net.ssl.keyStore`).
- **Algorithms:** Quine Enterprise accepts TLS 1.3 with AES-256-GCM and P-384 key exchange only.
- **Not authenticated:** a load balancer does not validate a target's certificate, so this hop is encrypted but the container is not authenticated. The security group limits the port to the load balancer.
- **JVM-wide settings:** the three algorithm limits are set through `https.protocols`, `https.cipherSuites` and `jdk.tls.namedGroups`. They also apply to outbound TLS connections that the JVM makes with its default settings. Set any of them in `java_opts` and the module leaves it alone.
- **Health checks:** the load balancer checks health over HTTPS. The container health check uses plain HTTP on `127.0.0.1:8081`, which serves the liveness and readiness endpoints only, so keep `health_check_path` on one of those.
- **Other TLS policies:** the load balancer takes its TLS settings toward targets from `ssl_policy`. Under a policy without TLS 1.3 it cannot connect to the container. Either set `enable_backend_tls = false`, or allow TLS 1.2 through `java_opts` (`https.protocols` and `https.cipherSuites`).

#### With Your Own Backend Certificate

Set `create_backend_tls_certificate = false`, and `backend_tls_secret_arn` to a Secrets Manager secret that you manage:

```hcl
module "quine_enterprise" {
  # ...
  create_backend_tls_certificate = false
  backend_tls_secret_arn         = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/backend-tls-AbCdEf"
}
```

The secret's value is a JSON object with two strings:

| Key | Value |
| --- | --- |
| `keystore` | A PKCS12 file, base64-encoded. It holds one private key with its certificate and any intermediates. Use an ECDSA P-384 key, or RSA 3072 or larger. |
| `password` | The password of that PKCS12 file. It must not be empty. |

PEM files do not work directly: the container image has no tool that turns a PEM private key into a Java keystore. Convert them once, then create the secret:

```bash
export KEYSTORE_PASSWORD="$(openssl rand -hex 24)"
openssl pkcs12 -export -inkey web.key -in web-chain.crt -out web.p12 -passout env:KEYSTORE_PASSWORD

KEYSTORE="$(base64 < web.p12)" jq -n '{keystore: env.KEYSTORE, password: env.KEYSTORE_PASSWORD}' |
  aws secretsmanager create-secret \
    --name quine-enterprise/backend-tls \
    --secret-string file:///dev/stdin \
    --query ARN --output text
```

- **In the task:** the init container imports the keystore into the one Quine Enterprise reads, under a random password of its own. Neither the key nor a password appears in the task definition or the log. Every task uses the same key.
- **ARN and KMS:** use the complete ARN, with the random suffix. The execution role may read that one secret. If a customer managed KMS key encrypts it, add the key's ARN to `secrets_kms_key_arns`. The secret may be created in the same configuration as this module, but tasks cannot start until it has a value.
- **Checks:** Terraform does not read the secret. If the file or its password is wrong, the init container fails and the task does not start.
- **Still not authenticated:** the load balancer does not validate this certificate either, nor its expiry.
- **Combinations:** the plan fails if only one of the two inputs is set. If the secret is created in the same configuration, its ARN is not known yet and the apply fails instead. Both are ignored when there is no backend TLS: `enable_https = false`, or `enable_backend_tls = false`.
- **Rotation:** this is your job. Update the secret, then run `aws ecs update-service --cluster <cluster> --service <service> --force-new-deployment`. Each task reads the secret's current version when it starts.

### Logging

| Name                 | Description                     | Type     | Default |
| -------------------- | ------------------------------- | -------- | ------- |
| `log_retention_days` | CloudWatch log retention (days) | `number` | `7`     |

### Security

| Name                                    | Description                                                                                                             | Type           | Default         |
| --------------------------------------- | ----------------------------------------------------------------------------------------------------------------------- | -------------- | --------------- |
| `additional_task_role_policy_arns`      | Additional IAM policies for task role                                                                                   | `list(string)` | `[]`            |
| `additional_execution_role_policy_arns` | Additional IAM policies for execution role                                                                              | `list(string)` | `[]`            |
| `secrets_kms_key_arns`                  | Customer managed KMS keys the execution role may decrypt secrets with. Secrets under the AWS managed keys need no entry | `list(string)` | `[]`            |

### Quine Enterprise Cluster

| Name                               | Description                                                              | Type     | Default |
| ---------------------------------- | ------------------------------------------------------------------------ | -------- | ------- |
| `cluster_target_size`              | Target number of cluster members (enables multi-member mode when > 1)    | `number` | `1`     |
| `enable_cluster_tls`               | Encrypt traffic between cluster members with mutual TLS (multi-member mode only) | `bool` | `true` |
| `create_cluster_tls_certificates`  | Create the cluster certificates. Set `false` to use your own | `bool` | `true` |
| `cluster_tls_secret_arn`           | Existing Secrets Manager secret with your own cluster certificates. Requires `create_cluster_tls_certificates = false`; see [With Your Own Cluster Certificates](#with-your-own-cluster-certificates) | `string` | `null` |
| `cluster_port`                     | Port for Pekko remoting (inter-node communication after cluster formation) | `number` | `25520` |
| `cluster_management_port`          | Port for Pekko cluster bootstrap HTTP discovery (contact point probing)  | `number` | `7626`  |
| `service_discovery_namespace_name` | Private DNS namespace name (defaults to `{project_name}.local`)          | `string` | `null`  |
| `java_opts`                        | Additional JVM options, passed via `JDK_JAVA_OPTIONS`. Plain text and logged at startup: no secrets | `string` | `""`    |

## Outputs

### Load Balancer

| Name               | Description                                      |
| ------------------ | ------------------------------------------------ |
| `alb_id`           | ALB ID                                           |
| `alb_arn`          | ALB ARN                                          |
| `alb_dns_name`     | ALB DNS name                                     |
| `alb_zone_id`      | ALB Route53 zone ID                              |
| `alb_url`          | Application URL                                  |
| `certificate_arn`  | ARN of the ACM certificate on the HTTPS listener |
| `target_group_arn` | Target group ARN                                 |

### ECS

| Name                           | Description              |
| ------------------------------ | ------------------------ |
| `ecs_cluster_id`               | ECS cluster ID           |
| `ecs_cluster_arn`              | ECS cluster ARN          |
| `ecs_cluster_name`             | ECS cluster name         |
| `ecs_service_id`               | ECS service ID           |
| `ecs_service_name`             | ECS service name         |
| `ecs_task_definition_arn`      | Task definition ARN      |
| `ecs_task_definition_family`   | Task definition family   |
| `ecs_task_definition_revision` | Task definition revision |

### CloudWatch

| Name                        | Description    |
| --------------------------- | -------------- |
| `cloudwatch_log_group_name` | Log group name |
| `cloudwatch_log_group_arn`  | Log group ARN  |

### IAM

| Name                           | Description         |
| ------------------------------ | ------------------- |
| `ecs_task_execution_role_arn`  | Execution role ARN  |
| `ecs_task_execution_role_name` | Execution role name |
| `ecs_task_role_arn`            | Task role ARN       |
| `ecs_task_role_name`           | Task role name      |

### Security Groups

| Name                          | Description                 |
| ----------------------------- | --------------------------- |
| `alb_security_group_id`       | ALB security group ID       |
| `ecs_tasks_security_group_id` | ECS tasks security group ID |

### Network

| Name         | Description |
| ------------ | ----------- |
| `vpc_id`     | VPC ID      |
| `subnet_ids` | Subnet IDs  |

### Quine Enterprise Cluster

| Name                                | Description                                              |
| ----------------------------------- | -------------------------------------------------------- |
| `cluster_target_size`               | Configured cluster target size                           |
| `is_multi_member_cluster`           | Whether running in multi-member cluster mode             |
| `service_discovery_namespace_id`    | AWS Cloud Map namespace ID (null if single-member)       |
| `service_discovery_namespace_arn`   | AWS Cloud Map namespace ARN (null if single-member)      |
| `service_discovery_namespace_name`  | AWS Cloud Map namespace name (null if single-member)     |
| `service_discovery_seed_service_id` | AWS Cloud Map seed service ID (null if single-member)    |
| `service_discovery_seed_service_arn`| AWS Cloud Map seed service ARN (null if single-member)   |
| `seed_dns_name`                     | DNS name for cluster seed discovery (empty if single)    |

## Examples

### Using with Custom VPC

```hcl
module "quine_enterprise" {
  source = "github.com/thatdot/terraform-aws-quine-enterprise?ref=v3.0.0"

  project_name    = "quine-enterprise"
  container_image = "your-registry/quine-enterprise:2.2.3"

  license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

  # Required: who may reach the load balancer. This range is a placeholder: use
  # your own, or ["0.0.0.0/0"] to open it to the internet
  alb_ingress_cidr_blocks = ["203.0.113.0/24"]

  domain_name    = "quine-enterprise.example.com"
  hosted_zone_id = "Z0123456789ABCDEFGHIJ"

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.public_subnets
}
```

### With Environment Variables

```hcl
module "quine_enterprise" {
  source = "github.com/thatdot/terraform-aws-quine-enterprise?ref=v3.0.0"

  project_name    = "quine-enterprise"
  container_image = "your-registry/quine-enterprise:2.2.3"

  license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

  # Required: who may reach the load balancer. This range is a placeholder: use
  # your own, or ["0.0.0.0/0"] to open it to the internet
  alb_ingress_cidr_blocks = ["203.0.113.0/24"]

  domain_name    = "quine-enterprise.example.com"
  hosted_zone_id = "Z0123456789ABCDEFGHIJ"

  # JVM options go through java_opts, which the module passes as JDK_JAVA_OPTIONS
  # (the variable the JVM reads; the image ignores JAVA_OPTS).
  # Keep the heap below container_memory (4096 MB by default).
  java_opts = "-Xms2g -Xmx3g"

  # Any Quine Enterprise setting can be set with a CONFIG_FORCE_* variable:
  # "." becomes "_" and "-" becomes "__" (quine.webserver.address below).
  container_environment = [
    {
      name  = "CONFIG_FORCE_quine_webserver_address"
      value = "0.0.0.0"
    }
  ]
}
```

Values in `java_opts` and `container_environment` are stored in plain text. Use `license_key_secret_arn` or `container_secrets` for anything sensitive.

### With Secrets

The license key has its own input, `license_key_secret_arn` (see [License Key](#license-key)). Use `container_secrets` for any other secret; each `valueFrom` must be a full ARN.

```hcl
module "quine_enterprise" {
  source = "github.com/thatdot/terraform-aws-quine-enterprise?ref=v3.0.0"

  project_name    = "quine-enterprise"
  container_image = "your-registry/quine-enterprise:2.2.3"

  license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

  # Required: who may reach the load balancer. This range is a placeholder: use
  # your own, or ["0.0.0.0/0"] to open it to the internet
  alb_ingress_cidr_blocks = ["203.0.113.0/24"]

  domain_name    = "quine-enterprise.example.com"
  hosted_zone_id = "Z0123456789ABCDEFGHIJ"

  container_secrets = [
    {
      name      = "DATABASE_PASSWORD"
      valueFrom = "arn:aws:secretsmanager:us-west-2:123456789012:secret:db-pass-AbCdEf"
    }
  ]
}
```

### With Your Own Certificate

```hcl
module "quine_enterprise" {
  source = "github.com/thatdot/terraform-aws-quine-enterprise?ref=v3.0.0"

  project_name    = "quine-enterprise"
  container_image = "your-registry/quine-enterprise:2.2.3"

  license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

  # Required: who may reach the load balancer. This range is a placeholder: use
  # your own, or ["0.0.0.0/0"] to open it to the internet
  alb_ingress_cidr_blocks = ["203.0.113.0/24"]

  # Use an existing certificate. With hosted_zone_id also set, the module still
  # creates the DNS record for domain_name.
  create_certificate = false
  certificate_arn    = "arn:aws:acm:us-west-2:123456789012:certificate/..."
  domain_name     = "quine-enterprise.example.com"
}
```

### With the Hybrid TLS Policy

```hcl
module "quine_enterprise" {
  source = "github.com/thatdot/terraform-aws-quine-enterprise?ref=v3.0.0"

  project_name    = "quine-enterprise"
  container_image = "your-registry/quine-enterprise:2.2.3"

  license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

  # Required: who may reach the load balancer. This range is a placeholder: use
  # your own, or ["0.0.0.0/0"] to open it to the internet
  alb_ingress_cidr_blocks = ["203.0.113.0/24"]

  domain_name    = "quine-enterprise.example.com"
  hosted_zone_id = "Z0123456789ABCDEFGHIJ"

  # Accept clients that offer only X25519, or only TLS 1.2
  ssl_policy = "ELBSecurityPolicy-TLS13-1-2-PQ-2025-09"
}
```

### Multi-Member Cluster

Deploy a 3-member Quine Enterprise cluster with DNS-based service discovery for high availability:

```hcl
module "quine_enterprise" {
  source = "github.com/thatdot/terraform-aws-quine-enterprise?ref=v3.0.0"

  project_name    = "quine-enterprise"
  container_image = "your-registry/quine-enterprise:2.2.3"

  license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

  # Required: who may reach the load balancer. This range is a placeholder: use
  # your own, or ["0.0.0.0/0"] to open it to the internet
  alb_ingress_cidr_blocks = ["203.0.113.0/24"]

  domain_name    = "quine-enterprise.example.com"
  hosted_zone_id = "Z0123456789ABCDEFGHIJ"

  # Multi-member cluster configuration (default is 1)
  cluster_target_size = 3

  # Container sizing for production cluster
  container_cpu    = 4096
  container_memory = 8192

  # Additional Java options for your workload
  java_opts = "-Xms4g -Xmx6g -Dquine.webserver.address=0.0.0.0"

  tags = {
    Team = "platform"
  }
}

output "seed_dns" {
  description = "DNS name for cluster seed discovery"
  value       = module.quine_enterprise.seed_dns_name
}
```

For a single-member deployment (non-clustered), leave `cluster_target_size` at its default of `1`:

```hcl
module "quine_enterprise" {
  source = "github.com/thatdot/terraform-aws-quine-enterprise?ref=v3.0.0"

  project_name    = "quine-enterprise-dev"
  container_image = "your-registry/quine-enterprise:2.2.3"

  license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

  # Required: who may reach the load balancer. This range is a placeholder: use
  # your own, or ["0.0.0.0/0"] to open it to the internet
  alb_ingress_cidr_blocks = ["203.0.113.0/24"]

  domain_name    = "quine-enterprise.example.com"
  hosted_zone_id = "Z0123456789ABCDEFGHIJ"

  # cluster_target_size defaults to 1: single-member mode, no service discovery
}
```


### Cluster Transport Encryption

In multi-member mode, cluster members talk to each other on `cluster_port`. The module encrypts that traffic with mutual TLS by default. There is nothing to configure. To supply the certificates yourself, see [With Your Own Cluster Certificates](#with-your-own-cluster-certificates).

How it works:

- The module creates a private CA and one node certificate, shared by every member, and stores them in one Secrets Manager secret.
- Members trust only that CA. A process without the node key cannot join the cluster or read its traffic.
- An init container in each task writes the key and certificates to a task volume, then exits. Quine Enterprise reads them from there. The init container reuses `container_image`, so there is no extra image to pull.

What to know, with the certificates the module creates:

| Topic | Detail |
| --- | --- |
| Algorithms | TLS 1.3 with `TLS_AES_256_GCM_SHA384` only. The node key is RSA-3072 (Pekko's PEM loader accepts RSA only), the CA key is ECDSA P-384, and the certificates are signed with SHA-384. The JVM is set to prefer P-384 key exchange, through `-Djdk.tls.namedGroups`, unless you set that option yourself in `java_opts`. The JVM chooses the handshake signature hash. This hop has no post-quantum key exchange. It stays inside your VPC, behind the cluster's security group. |
| Terraform state | The CA and node private keys are held in the Terraform state. Store the state encrypted, with access limited. |
| Certificate renewal | The node certificate is valid for 2 years, the CA for 10. `terraform apply` reissues the node certificate in its last 6 months and the CA in its last year. Run `terraform apply` at least once a year, or a restarted member will fail to join once the certificate has expired. |
| Applying a renewal | A reissued certificate is a new task definition, so the service deploys it. A reissued node certificate is signed by the same CA: members with the old and new certificate work together during the rolling deployment. A reissued CA is not: old and new members cannot talk, so stop the cluster (desired count 0) before that apply. |
| Turning it on or off | Members with and without TLS cannot talk to each other. Stop every member before you change `enable_cluster_tls` on a running cluster. |
| Container user | The init container and Quine Enterprise run from the same image, as the same user, and the key file is readable by that user only. |
| Not covered | The cluster management port (`cluster_management_port`) carries membership discovery only and stays plain HTTP, limited to the cluster's security group. |

To run without it, set `enable_cluster_tls = false`.

#### With Your Own Cluster Certificates

Set `create_cluster_tls_certificates = false`, and `cluster_tls_secret_arn` to a Secrets Manager secret that you manage:

```hcl
module "quine_enterprise" {
  # ...
  cluster_target_size             = 3
  create_cluster_tls_certificates = false
  cluster_tls_secret_arn          = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/cluster-tls-AbCdEf"
}
```

The module then creates no CA, certificate or secret of its own, so it puts no private key in the Terraform state. Set the secret's value outside Terraform (as below) to keep it that way. The execution role may read that one secret.

The secret's value is a JSON object with three keys, each a PEM string:

| Key | Value |
| --- | --- |
| `key` | The node's private key: RSA, unencrypted, PKCS#8 (`BEGIN PRIVATE KEY`) or PKCS#1 (`BEGIN RSA PRIVATE KEY`), with no other text around the PEM block. It must be RSA because Pekko's PEM loader accepts no other type. Use 3072 bits or more. |
| `cert` | The node certificate for that key, shared by every member. The CA in `ca` must issue it directly: Pekko reads one certificate, so an intermediate chain does not work. It needs a common name or a DNS name. If it has an extended key usage, include both server and client authentication. |
| `ca` | The CA certificate, one only. Members trust every certificate it issues that shares a name with their own, so use a CA dedicated to this cluster. Do not store the CA's private key here. |

Create it from PEM files:

```bash
jq -n --rawfile key tls.key --rawfile cert tls.crt --rawfile ca ca.crt \
  '{key: $key, cert: $cert, ca: $ca}' |
  aws secretsmanager create-secret \
    --name quine-enterprise/cluster-tls \
    --secret-string file:///dev/stdin \
    --query ARN --output text
```

- **ARN:** use the complete ARN, with the random suffix. The secret may be created in the same configuration as this module, but tasks cannot start until it has a value.
- **KMS:** if a customer managed KMS key encrypts the secret, add the key's ARN to `secrets_kms_key_arns`. The key's policy must also let the execution role use it.
- **Checks:** Terraform does not read the secret, so it cannot check the contents. If a key is missing from the JSON, the tasks do not start. If a certificate is wrong, the members cannot connect to each other.
- **Combinations:** the plan fails if only one of the two inputs is set. If the secret is created in the same configuration, its ARN is not known yet and the apply fails instead. Both are ignored when there is no cluster TLS: `enable_cluster_tls = false`, or `cluster_target_size = 1`.

Rotation is your job. Terraform does not track the certificate's expiry or the secret's versions. Each task reads the secret's current version when it starts, and running tasks keep what they read.

| Change | What to do |
| --- | --- |
| New node certificate from the same CA | Keep at least one name (common name or DNS name) the same: members check that a peer's certificate shares a name with their own. Update the secret, then run `aws ecs update-service --cluster <cluster> --service <service> --force-new-deployment`. Old and new members work together during the rolling deployment. |
| New CA, or no name in common | Old and new members cannot talk to each other. Stop the cluster first (`--desired-count 0`) and wait for every task to stop. Then update the secret and set the desired count back. |
| Switching a running cluster between the module's certificates and your own | This changes the CA. Stop the cluster, run `terraform apply`, then set the desired count back. |

Rotate before the certificate expires. After that, members that restart cannot join.

## Upgrading

### From 2.x to 3.0

Version 3.0 makes the secure settings the defaults. Review each row before you upgrade.

| Change                                                         | What you must do                                                                                                                                             |
| -------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `alb_ingress_cidr_blocks` has no default                       | Set it to the IPv4 CIDR blocks that may reach the load balancer. `["0.0.0.0/0"]` keeps the 2.x behaviour, open to the internet.                            |
| HTTPS is on by default (`enable_https = true`)                 | Set `domain_name` and `hosted_zone_id`, or `create_certificate = false` and `certificate_arn`. To keep plain HTTP, set `enable_https = false`.                                                |
| The module issues the certificate and DNS record               | If you created them yourself, either keep passing `certificate_arn` and add `create_certificate = false`, or remove yours and let the module create them.                                         |
| Traffic from the load balancer to the containers is encrypted (`enable_backend_tls = true`) | Usually nothing. The target group is replaced by an HTTPS one and the service redeploys. If `health_check_path` is not the liveness or readiness endpoint, or a port you use is 8081, change it or set `enable_backend_tls = false`. To use your own certificate, set `create_backend_tls_certificate = false` and `backend_tls_secret_arn`. |
| Backend TLS limits the JVM's TLS settings, which also apply to outbound connections | Make sure the servers Quine Enterprise connects to over TLS, such as Kafka or ClickHouse, accept TLS 1.3 with AES-256 and P-384 key exchange. If a server does not, override `jdk.tls.namedGroups`, `https.protocols` or `https.cipherSuites` in `java_opts`, or set `enable_backend_tls = false`. |
| `ssl_policy` defaults to a CNSA 2.0 policy                     | Nothing if your clients support TLS 1.3 with AES-256 and either ML-KEM-1024 or P-384. Otherwise set `ssl_policy = "ELBSecurityPolicy-TLS13-1-2-PQ-2025-09"`. |
| `kms:Decrypt` is no longer granted on every key                | If a secret is encrypted with a customer managed KMS key, list the key in `secrets_kms_key_arns`. Secrets under the AWS managed keys need nothing.           |
| `alb_url` reports `https://<domain_name>` when a domain is set | Update anything that parses this output.                                                                                                                     |
| Traffic between cluster members is encrypted (`enable_cluster_tls = true`) | Plan for a short outage of a multi-member cluster: members with and without TLS cannot talk to each other, so stop the cluster (set the service's desired count to 0) before you apply. Run `terraform init -upgrade` for the new `tls` provider. To keep plain TCP, set `enable_cluster_tls = false`. To use your own certificates, set `create_cluster_tls_certificates = false` and `cluster_tls_secret_arn`. |

`domain_name`, `hosted_zone_id`, `create_certificate`, `enable_backend_tls`, `create_backend_tls_certificate`, `backend_tls_secret_arn`, `enable_cluster_tls`, `create_cluster_tls_certificates` and `cluster_tls_secret_arn` are new in 3.0. `alb_ingress_cidr_blocks`, `enable_https`, `certificate_arn`, `ssl_policy` and `secrets_kms_key_arns` all exist in 2.1, where `alb_ingress_cidr_blocks` defaults to `["0.0.0.0/0"]`. Set them explicitly there first, and the upgrade to 3.0 changes nothing for those settings, except that `certificate_arn` also needs `create_certificate = false`.

Three defaults stay as they were, so that a deployment into the default VPC works and can be removed:

- `assign_public_ip = true`: with no network given, the module uses the default VPC's subnets, which are normally public. Tasks there need a public IP to pull the image and reach the license server. Set `false` for private subnets with a NAT gateway.
- `internal_alb = false`: an internal load balancer is reachable only from inside the VPC or a network connected to it. `alb_ingress_cidr_blocks` limits who can connect.
- `enable_deletion_protection = false`: deletion protection blocks `terraform destroy`. Set `true` in production.

### From Direct Terraform to Module

If you were previously using this as a standalone Terraform configuration:

1. Add provider configuration to your root module
2. Call this as a module instead of applying directly
3. Run `terraform state mv` commands to move resources into the module

## Contributing

Contributions are welcome! Please read the [contributing guidelines](CONTRIBUTING.md) first.

## License

Apache 2.0 - See [LICENSE](LICENSE) for details.

## Authors

- Your Organization

## Related Projects

- [Quine Enterprise](https://quine.io/) - Enterprise streaming graph for connected data
- [thatDot](https://thatdot.com/) - Company behind Quine Enterprise
