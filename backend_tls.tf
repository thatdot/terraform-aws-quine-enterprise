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

  # Creates the keystore and the argument file, using bash builtins and the
  # JDK's keytool only: the container images ship few other tools. The password
  # is random per task and reaches keytool through the environment, not its
  # command line.
  backend_tls_init_script = join(" && ", [
    "umask 077",
    "export BACKEND_TLS_PASS=\"$SRANDOM$SRANDOM$SRANDOM$SRANDOM$RANDOM$RANDOM\"",
    "\"$(command -v keytool || echo \"$${JAVA_HOME:-/opt/java/openjdk}/bin/keytool\")\" -genkeypair -alias web -keyalg EC -groupname secp384r1 -sigalg SHA384withECDSA -dname \"CN=${var.project_name}-backend\" -validity 3650 -storetype PKCS12 -keystore ${local.backend_tls_dir}/web.p12 -storepass:env BACKEND_TLS_PASS",
    "printf -- '-Djavax.net.ssl.keyStorePassword=%s\\n' \"$BACKEND_TLS_PASS\" > ${local.backend_tls_dir}/jvm.args",
  ])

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
  # It reuses the product image, for its bash and keytool.
  backend_tls_init_container_definition = {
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
