# -----------------------------------------------------------------------------
# Backend TLS (load balancer to container)
# -----------------------------------------------------------------------------
# With HTTPS on, the module also encrypts the hop from the load balancer to the
# Quine Enterprise container, so that no part of a request crosses the VPC in
# plain text:
#
# - An init container creates a self-signed ECDSA P-384 certificate in a
#   PKCS12 keystore, on a volume shared with the Quine Enterprise container.
#   Each task has its own key, which never leaves the task: it is not in
#   Secrets Manager and not in the Terraform state.
# - Quine Enterprise serves HTTPS on container_port from that keystore, with
#   TLS 1.3, AES-256-GCM and P-384 key exchange only.
# - The target group and its health check use HTTPS.
#
# With create_backend_tls_certificate = false, the certificate comes from the
# caller's secret (backend_tls_secret_arn) instead: a base64 PKCS12 keystore and
# its password. The init container imports it into the same keystore file, under
# a password of its own, so the JVM settings are the same either way. The choice
# is an explicit flag, not "is backend_tls_secret_arn null", so that a secret
# created in the same configuration (its ARN unknown until apply) can still be
# planned.
#
# A load balancer does not validate the certificate of a target, so a
# self-signed certificate is enough. It encrypts this hop and does not
# authenticate the container; the security groups limit who can reach it.
#
# Quine Enterprise reads the keystore password from a JVM system property only.
# The init container writes it to a JVM argument file on the shared volume, so
# it appears neither in the task definition nor in the container log.
# -----------------------------------------------------------------------------

locals {
  # The load balancer speaks TLS 1.3 to targets only when a listener has a
  # TLS 1.3 policy, so backend TLS depends on the HTTPS listener.
  backend_tls_enabled = var.enable_https && var.enable_backend_tls

  # Create a certificate in each task, unless the caller brings their own
  create_backend_tls_certificate = local.backend_tls_enabled && var.create_backend_tls_certificate

  # The caller's secret. A missing one is reported by a precondition on the task
  # definition.
  use_own_backend_tls_certificate = local.backend_tls_enabled && !var.create_backend_tls_certificate
  backend_tls_secret_arn          = var.backend_tls_secret_arn != null ? var.backend_tls_secret_arn : ""

  # Where the keystore and the JVM argument file are mounted in the containers
  backend_tls_dir = "/run/backend-tls"

  backend_tls_volume_name    = "backend-tls"
  backend_tls_init_container = "backend-tls-init"

  # Plain HTTP port for the container health check. It serves the liveness and
  # readiness endpoints only, and Quine Enterprise binds it to 127.0.0.1.
  backend_tls_health_port = 8081

  backend_tls_java_opts = local.backend_tls_enabled ? join(" ", compact([
    "-Dquine.webserver.use-tls=true",
    "-Dquine.webserver.use-mtls.health-endpoints.enabled=true",
    "-Dquine.webserver.use-mtls.health-endpoints.port=${local.backend_tls_health_port}",
    "-Djavax.net.ssl.keyStore=${local.backend_tls_dir}/web.p12",
    "-Djavax.net.ssl.keyStoreType=PKCS12",
    # The keystore password, written by the init container
    "@${local.backend_tls_dir}/jvm.args",
    # TLS 1.3 with AES-256 only. These are JVM-wide settings, so each is left
    # alone when the caller sets it through java_opts.
    strcontains(var.java_opts, "https.protocols") ? "" : "-Dhttps.protocols=TLSv1.3",
    strcontains(var.java_opts, "https.cipherSuites") ? "" : "-Dhttps.cipherSuites=TLS_AES_256_GCM_SHA384",
  ])) : ""

  # Puts a new self-signed certificate in the keystore
  backend_tls_create_keystore_commands = [
    "\"$(command -v keytool || echo \"$${JAVA_HOME:-/opt/java/openjdk}/bin/keytool\")\" -genkeypair -alias web -keyalg EC -groupname secp384r1 -sigalg SHA384withECDSA -dname \"CN=${var.project_name}-backend\" -validity 3650 -storetype PKCS12 -keystore ${local.backend_tls_dir}/web.p12 -storepass:env BACKEND_TLS_PASS",
  ]

  # Puts the caller's certificate in the keystore. The decoded file stays in the
  # init container, off the shared volume. Current images have base64 but no
  # openssl, and keytool cannot import a PEM private key, hence a PKCS12 input.
  backend_tls_import_keystore_commands = [
    "printf '%s' \"$BACKEND_TLS_KEYSTORE\" | base64 -d > /tmp/own.p12",
    "\"$(command -v keytool || echo \"$${JAVA_HOME:-/opt/java/openjdk}/bin/keytool\")\" -importkeystore -noprompt -srckeystore /tmp/own.p12 -srcstoretype PKCS12 -srcstorepass:env BACKEND_TLS_KEYSTORE_PASSWORD -destkeystore ${local.backend_tls_dir}/web.p12 -deststoretype PKCS12 -deststorepass:env BACKEND_TLS_PASS",
  ]

  # Creates the keystore and the argument file, using bash, base64 and the JDK's
  # keytool only: the container images ship few other tools. The password is
  # random per task and reaches keytool through the environment, not its command
  # line.
  backend_tls_init_script = join(" && ", concat(
    [
      "umask 077",
      "export BACKEND_TLS_PASS=\"$SRANDOM$SRANDOM$SRANDOM$SRANDOM$RANDOM$RANDOM\"",
    ],
    local.use_own_backend_tls_certificate ? local.backend_tls_import_keystore_commands : local.backend_tls_create_keystore_commands,
    [
      "printf -- '-Djavax.net.ssl.keyStorePassword=%s\\n' \"$BACKEND_TLS_PASS\" > ${local.backend_tls_dir}/jvm.args",
    ]
  ))

  # Added to the Quine Enterprise container: read the files, after they exist
  backend_tls_main_container_settings = {
    mountPoints = [
      {
        sourceVolume  = local.backend_tls_volume_name
        containerPath = local.backend_tls_dir
        readOnly      = true
      }
    ]
    dependsOn = [
      {
        containerName = local.backend_tls_init_container
        condition     = "SUCCESS"
      }
    ]
  }

  # Init container: creates the keystore on the shared volume and exits.
  # It reuses the product image, for its bash and keytool. It receives a secret
  # only when the caller brings their own certificate.
  backend_tls_init_container_definition = merge(local.backend_tls_init_container_base, {
    for key, value in {
      secrets = local.use_own_backend_tls_certificate ? [
        { name = "BACKEND_TLS_KEYSTORE", valueFrom = "${local.backend_tls_secret_arn}:keystore::" },
        { name = "BACKEND_TLS_KEYSTORE_PASSWORD", valueFrom = "${local.backend_tls_secret_arn}:password::" },
      ] : []
    } : key => value if length(value) > 0
  })

  backend_tls_init_container_base = {
    name       = local.backend_tls_init_container
    image      = var.container_image
    essential  = false
    entryPoint = ["/bin/bash", "-c"]
    command    = [local.backend_tls_init_script]

    mountPoints = [
      {
        sourceVolume  = local.backend_tls_volume_name
        containerPath = local.backend_tls_dir
        readOnly      = false
      }
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.ecs.name
        "awslogs-region"        = local.aws_region
        "awslogs-stream-prefix" = "backend-tls-init"
      }
    }
  }
}
