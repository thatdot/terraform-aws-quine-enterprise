# -----------------------------------------------------------------------------
# Cluster Transport TLS
# -----------------------------------------------------------------------------
# Cluster members exchange data on cluster_port, including credentials stored
# in the graph's configuration. In multi-member mode the module encrypts that
# traffic with mutual TLS (Pekko Artery "tls-tcp"):
#
# - A private CA and one node certificate, shared by every member, are created
#   here and stored in Secrets Manager. Members trust only this CA, so holding
#   the node key is what admits a member to the cluster.
# - An init container writes the PEM files to a volume shared with the Quine
#   Enterprise container, because ECS injects secrets as environment variables
#   and Pekko reads key material from files.
#
# With create_cluster_tls_certificates = false, the caller's secret
# (cluster_tls_secret_arn) takes the place of the module's: nothing below the
# locals is created, and the init container reads the secret the same way. The
# choice is an explicit flag, not "is cluster_tls_secret_arn null", so that a
# secret created in the same configuration (its ARN unknown until apply) can
# still be planned.
#
# Pekko's PEM key loader accepts RSA keys only, so the node key is RSA-3072.
# The CA key is ECDSA P-384, which signs the certificates with SHA-384. The
# node certificate must be issued directly by the CA.
# -----------------------------------------------------------------------------

locals {
  cluster_tls_enabled = local.is_multi_member_cluster && var.enable_cluster_tls

  # Create the CA, the node certificate and their secret, unless the caller
  # brings their own
  create_cluster_tls_certificates = local.cluster_tls_enabled && var.create_cluster_tls_certificates

  # Where the PEM files are mounted in the containers
  cluster_tls_dir = "/run/cluster-tls"

  cluster_tls_volume_name    = "cluster-tls"
  cluster_tls_init_container = "cluster-tls-init"

  cluster_tls_java_opts = local.cluster_tls_enabled ? join(" ", [
    "-Dpekko.remote.artery.transport=tls-tcp",
    "-Dpekko.remote.artery.ssl.ssl-engine-provider=org.apache.pekko.remote.artery.tcp.ssl.RotatingKeysSSLEngineProvider",
    "-Dpekko.remote.artery.ssl.rotating-keys-engine.key-file=${local.cluster_tls_dir}/tls.key",
    "-Dpekko.remote.artery.ssl.rotating-keys-engine.cert-file=${local.cluster_tls_dir}/tls.crt",
    "-Dpekko.remote.artery.ssl.rotating-keys-engine.ca-cert-file=${local.cluster_tls_dir}/ca.crt",
    # TLS 1.3 with AES-256 only (Pekko's default list also allows AES-128)
    "-Dpekko.remote.artery.ssl.rotating-keys-engine.protocol=TLSv1.3",
    "-Dpekko.remote.artery.ssl.rotating-keys-engine.enabled-algorithms.0=TLS_AES_256_GCM_SHA384",
  ]) : ""

  # Writes each PEM from its environment variable to the shared volume, using
  # bash builtins only: the container images ship few other tools.
  cluster_tls_init_script = join(" && ", [
    "umask 077",
    "printf '%s' \"$CLUSTER_TLS_KEY\" > ${local.cluster_tls_dir}/tls.key",
    "printf '%s' \"$CLUSTER_TLS_CERT\" > ${local.cluster_tls_dir}/tls.crt",
    "printf '%s' \"$CLUSTER_TLS_CA\" > ${local.cluster_tls_dir}/ca.crt",
  ])

  # The secret in use: the module's or the caller's. A missing one is reported
  # by a precondition on the task definition.
  cluster_tls_secret_arn = (
    !local.cluster_tls_enabled ? "" :
    local.create_cluster_tls_certificates ? aws_secretsmanager_secret.cluster_tls[0].arn :
    var.cluster_tls_secret_arn != null ? var.cluster_tls_secret_arn : ""
  )

  # The task definition names the exact version of the module's secret. A
  # reissued certificate is a new version, so it produces a new task definition
  # and the service deploys it; a reference without a version would leave running
  # tasks on the old certificate until it expired. The caller's secret is rotated
  # outside Terraform, so its version is left empty: each task reads the current
  # one when it starts.
  cluster_tls_secret_version_id = local.create_cluster_tls_certificates ? aws_secretsmanager_secret_version.cluster_tls[0].version_id : ""

  # Added to the Quine Enterprise container: read the files, after they exist
  cluster_tls_main_container_settings = {
    mountPoints = [
      {
        sourceVolume  = local.cluster_tls_volume_name
        containerPath = local.cluster_tls_dir
        readOnly      = true
      }
    ]
    dependsOn = [
      {
        containerName = local.cluster_tls_init_container
        condition     = "SUCCESS"
      }
    ]
  }

  # Init container: writes the key material to the shared volume and exits.
  # It reuses the product image, for its bash.
  cluster_tls_init_container_definition = {
    name       = local.cluster_tls_init_container
    image      = var.container_image
    essential  = false
    entryPoint = ["/bin/bash", "-c"]
    command    = [local.cluster_tls_init_script]

    secrets = [
      { name = "CLUSTER_TLS_KEY", valueFrom = "${local.cluster_tls_secret_arn}:key::${local.cluster_tls_secret_version_id}" },
      { name = "CLUSTER_TLS_CERT", valueFrom = "${local.cluster_tls_secret_arn}:cert::${local.cluster_tls_secret_version_id}" },
      { name = "CLUSTER_TLS_CA", valueFrom = "${local.cluster_tls_secret_arn}:ca::${local.cluster_tls_secret_version_id}" },
    ]

    mountPoints = [
      {
        sourceVolume  = local.cluster_tls_volume_name
        containerPath = local.cluster_tls_dir
        readOnly      = false
      }
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.ecs.name
        "awslogs-region"        = local.aws_region
        "awslogs-stream-prefix" = "cluster-tls-init"
      }
    }
  }
}

# Private CA for the cluster
resource "tls_private_key" "cluster_ca" {
  count = local.create_cluster_tls_certificates ? 1 : 0

  algorithm   = "ECDSA"
  ecdsa_curve = "P384"

  lifecycle {
    precondition {
      condition     = var.cluster_tls_secret_arn == null
      error_message = "cluster_tls_secret_arn is set, but the module is also creating the cluster certificates. Set create_cluster_tls_certificates = false to use your own."
    }
  }
}

resource "tls_self_signed_cert" "cluster_ca" {
  count = local.create_cluster_tls_certificates ? 1 : 0

  private_key_pem = tls_private_key.cluster_ca[0].private_key_pem

  subject {
    common_name = "${var.project_name}-cluster-ca"
  }

  is_ca_certificate     = true
  validity_period_hours = 87600 # 10 years
  early_renewal_hours   = 8760  # reissue on apply in the last year
  allowed_uses          = ["cert_signing", "crl_signing"]
}

# Node certificate, shared by every cluster member
resource "tls_private_key" "cluster_node" {
  count = local.create_cluster_tls_certificates ? 1 : 0

  algorithm = "RSA"
  rsa_bits  = 3072
}

resource "tls_cert_request" "cluster_node" {
  count = local.create_cluster_tls_certificates ? 1 : 0

  private_key_pem = tls_private_key.cluster_node[0].private_key_pem

  subject {
    common_name = "${var.project_name}-cluster"
  }
}

resource "tls_locally_signed_cert" "cluster_node" {
  count = local.create_cluster_tls_certificates ? 1 : 0

  cert_request_pem   = tls_cert_request.cluster_node[0].cert_request_pem
  ca_private_key_pem = tls_private_key.cluster_ca[0].private_key_pem
  ca_cert_pem        = tls_self_signed_cert.cluster_ca[0].cert_pem

  validity_period_hours = 17520 # 2 years
  early_renewal_hours   = 4380  # reissue on apply in the last 6 months
  allowed_uses          = ["digital_signature", "key_encipherment", "server_auth", "client_auth"]
}

# The key material, for ECS to inject into the init container
resource "aws_secretsmanager_secret" "cluster_tls" {
  count = local.create_cluster_tls_certificates ? 1 : 0

  name_prefix             = "${var.project_name}/cluster-tls-"
  description             = "Private key, certificate and CA certificate for ${var.project_name} cluster transport TLS"
  recovery_window_in_days = 0

  tags = merge(
    local.common_tags,
    {
      Name = "${var.project_name}-cluster-tls"
    }
  )
}

resource "aws_secretsmanager_secret_version" "cluster_tls" {
  count = local.create_cluster_tls_certificates ? 1 : 0

  secret_id = aws_secretsmanager_secret.cluster_tls[0].id
  secret_string = jsonencode({
    key  = tls_private_key.cluster_node[0].private_key_pem_pkcs8
    cert = tls_locally_signed_cert.cluster_node[0].cert_pem
    ca   = tls_self_signed_cert.cluster_ca[0].cert_pem
  })
}
