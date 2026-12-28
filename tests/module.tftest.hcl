# Plan-only tests against a mocked AWS provider: no account or credentials needed.
#   terraform init -backend=false && terraform test

mock_provider "aws" {
  mock_data "aws_region" {
    defaults = {
      name = "us-west-2"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_vpc" {
    defaults = {
      id = "vpc-12345678"
    }
  }

  mock_data "aws_subnets" {
    defaults = {
      ids = ["subnet-11111111", "subnet-22222222"]
    }
  }
}

variables {
  project_name    = "qe-test"
  container_image = "thatdot/quine-enterprise:2.2.3"
  domain_name     = "quine-enterprise.example.com"
  hosted_zone_id  = "Z0123456789ABCDEFGHIJ"

  alb_ingress_cidr_blocks = ["203.0.113.0/24"]
}

run "defaults" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf:key::"
  }

  assert {
    condition     = aws_lb_target_group.main.health_check[0].path == "/api/v2/system/liveness"
    error_message = "ALB health check should default to the v2 liveness endpoint."
  }

  assert {
    condition     = aws_ecs_service.main.health_check_grace_period_seconds == 60
    error_message = "The service should give new tasks a 60 second health check grace period by default."
  }

  # Element 3 is the probe script itself; the rest pins how it is invoked
  assert {
    condition = concat(
      slice(jsondecode(aws_ecs_task_definition.main.container_definitions)[0].healthCheck.command, 0, 3),
      slice(jsondecode(aws_ecs_task_definition.main.container_definitions)[0].healthCheck.command, 4, 7)
    ) == ["CMD", "/bin/bash", "-c", "healthcheck", "8081", "/api/v2/system/liveness"]
    error_message = "Container health check should run under bash against the plain health port and the v2 liveness endpoint."
  }

  assert {
    condition = jsondecode(aws_ecs_task_definition.main.container_definitions)[0].secrets == [
      {
        name      = "CONFIG_FORCE_quine_license__key"
        valueFrom = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf:key::"
      }
    ]
    error_message = "License key must be injected as the CONFIG_FORCE_quine_license__key container secret."
  }

  assert {
    condition = one([
      for env in jsondecode(aws_ecs_task_definition.main.container_definitions)[0].environment :
      env.value if env.name == "JDK_JAVA_OPTIONS"
    ]) == "-Dconfig.override_with_env_vars=true -Dquine.cluster.target-size=1 -Dquine.webserver.use-tls=true -Dquine.webserver.use-mtls.health-endpoints.enabled=true -Dquine.webserver.use-mtls.health-endpoints.port=8081 -Djavax.net.ssl.keyStore=/run/backend-tls/web.p12 -Djavax.net.ssl.keyStoreType=PKCS12 @/run/backend-tls/jvm.args -Dhttps.protocols=TLSv1.3 -Dhttps.cipherSuites=TLS_AES_256_GCM_SHA384 -Djdk.tls.namedGroups=secp384r1"
    error_message = "JDK_JAVA_OPTIONS must enable CONFIG_FORCE_* overrides and backend TLS, and carry neither the license key nor the keystore password."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.ecs_task_execution_secrets.policy).Statement[0].Resource == ["arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"]
    error_message = "Execution role must be granted the bare secret ARN (without the json-key suffix)."
  }
}

run "user_secrets_are_granted_once_without_ecs_suffix" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:ssm:us-west-2:123456789012:parameter/quine-enterprise/license-key"
    java_opts              = "-Xmx3g"
    container_secrets = [
      { name = "DB_USER", valueFrom = "arn:aws:secretsmanager:us-west-2:123456789012:secret:db-AbCdEf:username::" },
      { name = "DB_PASS", valueFrom = "arn:aws:secretsmanager:us-west-2:123456789012:secret:db-AbCdEf:password::" },
      { name = "API_KEY", valueFrom = "arn:aws:ssm:us-west-2:123456789012:parameter/quine/api-key" },
    ]
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.ecs_task_execution_secrets.policy).Statement[0].Resource == [
      "arn:aws:ssm:us-west-2:123456789012:parameter/quine-enterprise/license-key",
      "arn:aws:secretsmanager:us-west-2:123456789012:secret:db-AbCdEf",
      "arn:aws:ssm:us-west-2:123456789012:parameter/quine/api-key",
    ]
    error_message = "Execution role should be granted each secret once, by its bare ARN."
  }

  assert {
    condition = startswith(one([
      for env in jsondecode(aws_ecs_task_definition.main.container_definitions)[0].environment :
      env.value if env.name == "JDK_JAVA_OPTIONS"
    ]), "-Xmx3g -Dconfig.override_with_env_vars=true")
    error_message = "User java_opts must come first in JDK_JAVA_OPTIONS, followed by the module's options."
  }
}

run "rejects_duplicate_container_variable_names" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    container_environment = [
      { name = "JDK_JAVA_OPTIONS", value = "-Xmx6g" },
      { name = "CONFIG_FORCE_quine_license__key", value = "not-a-real-key" },
    ]
    container_secrets = [
      { name = "JDK_JAVA_OPTIONS", valueFrom = "arn:aws:ssm:us-west-2:123456789012:parameter/x" },
      { name = "CONFIG_FORCE_quine_license__key", valueFrom = "arn:aws:ssm:us-west-2:123456789012:parameter/y" },
    ]
  }

  expect_failures = [
    aws_ecs_task_definition.main,
  ]
}

run "rejects_malformed_inputs" {
  command = plan

  variables {
    license_key_secret_arn = "quine-enterprise/license-key"
    container_secrets      = [{ name = "DB_PASS", valueFrom = "arn:aws:ssm:us-west-2:123456789012:parameter/db-pass\n" }]
  }

  expect_failures = [
    var.license_key_secret_arn,
    var.container_secrets,
  ]
}

run "license_secret_created_in_same_configuration" {
  command = plan

  module {
    source = "./tests/fixtures/inline_secret"
  }
}




run "alb_ingress_is_limited_to_the_given_cidr_blocks" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
  }

  assert {
    condition     = aws_security_group_rule.alb_http_ingress.cidr_blocks == tolist(["203.0.113.0/24"]) && aws_security_group_rule.alb_https_ingress[0].cidr_blocks == tolist(["203.0.113.0/24"])
    error_message = "Only the given CIDR blocks should reach the load balancer."
  }
}

run "rejects_empty_alb_ingress" {
  command = plan

  variables {
    license_key_secret_arn  = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    alb_ingress_cidr_blocks = []
  }

  expect_failures = [
    var.alb_ingress_cidr_blocks,
  ]
}

run "rejects_malformed_alb_ingress" {
  command = plan

  variables {
    license_key_secret_arn  = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    alb_ingress_cidr_blocks = ["203.0.113.0/24", "203.0.113.7"]
  }

  expect_failures = [
    var.alb_ingress_cidr_blocks,
  ]
}

run "rejects_ipv6_alb_ingress" {
  command = plan

  variables {
    license_key_secret_arn  = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    alb_ingress_cidr_blocks = ["203.0.113.0/24", "::/0"]
  }

  expect_failures = [
    var.alb_ingress_cidr_blocks,
  ]
}

run "rejects_malformed_kms_key_arns" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    secrets_kms_key_arns   = ["alias/my-key"]
  }

  expect_failures = [
    var.secrets_kms_key_arns,
  ]
}

run "https_is_on_by_default_with_a_cnsa_2_policy_and_p384_certificate" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
  }

  assert {
    condition     = aws_lb_listener.https[0].ssl_policy == "ELBSecurityPolicy-TLS13-1-3-CNSA2-INTEROP1-FIPS-PQ-2026-07"
    error_message = "The HTTPS listener should exist by default and use the CNSA 2.0 policy."
  }

  assert {
    condition     = aws_acm_certificate.this[0].key_algorithm == "EC_secp384r1" && aws_acm_certificate.this[0].domain_name == "quine-enterprise.example.com"
    error_message = "The module should issue an ECDSA P-384 certificate for domain_name."
  }

  assert {
    condition     = aws_lb_listener.http.default_action[0].type == "redirect"
    error_message = "HTTP should redirect to HTTPS by default."
  }

  assert {
    condition     = length(aws_route53_record.alb_alias) == 1 && output.alb_url == "https://quine-enterprise.example.com"
    error_message = "The module should create the alias record and report the HTTPS URL of the domain."
  }
}

run "https_needs_a_domain_or_a_certificate" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    domain_name            = null
    hosted_zone_id         = null
  }

  expect_failures = [
    aws_acm_certificate.this,
  ]
}

run "provided_certificate_is_used_as_is" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    domain_name            = null
    hosted_zone_id         = null
    create_certificate     = false
    certificate_arn        = "arn:aws:acm:us-west-2:123456789012:certificate/12345678-1234-1234-1234-123456789012"
  }

  assert {
    condition     = aws_lb_listener.https[0].certificate_arn == "arn:aws:acm:us-west-2:123456789012:certificate/12345678-1234-1234-1234-123456789012"
    error_message = "A provided certificate should be used on the listener."
  }

  assert {
    condition     = length(aws_acm_certificate.this) == 0 && length(aws_route53_record.alb_alias) == 0
    error_message = "With certificate_arn and no domain, the module should issue no certificate and create no DNS record."
  }
}

run "certificate_arn_needs_create_certificate_off" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    certificate_arn        = "arn:aws:acm:us-west-2:123456789012:certificate/12345678-1234-1234-1234-123456789012"
  }

  expect_failures = [
    aws_acm_certificate.this,
  ]
}

run "own_certificate_is_required_when_the_module_issues_none" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    create_certificate     = false
  }

  expect_failures = [
    aws_lb_listener.https,
  ]
}

run "certificate_created_in_same_configuration" {
  command = plan

  module {
    source = "./tests/fixtures/inline_certificate"
  }
}

run "dns_record_is_created_without_https" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    enable_https           = false
  }

  assert {
    condition     = length(aws_route53_record.alb_alias) == 1 && output.alb_url == "http://quine-enterprise.example.com"
    error_message = "With a domain and zone, the alias record should exist with HTTPS off, so that alb_url resolves."
  }
}

run "https_can_be_turned_off" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    domain_name            = null
    hosted_zone_id         = null
    enable_https           = false
  }

  assert {
    condition     = length(aws_lb_listener.https) == 0 && length(aws_acm_certificate.this) == 0
    error_message = "With enable_https = false there should be no HTTPS listener and no certificate."
  }

  assert {
    condition     = aws_lb_listener.http.default_action[0].type == "forward"
    error_message = "With enable_https = false, HTTP should forward to the service."
  }

  assert {
    condition     = aws_lb_target_group.main.protocol == "HTTP" && length(jsondecode(aws_ecs_task_definition.main.container_definitions)) == 1 && !strcontains(local.java_opts_value, "use-tls")
    error_message = "Without an HTTPS listener there should be no backend TLS."
  }
}

run "no_kms_grant_by_default" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
  }

  assert {
    condition     = length(jsondecode(aws_iam_role_policy.ecs_task_execution_secrets.policy).Statement) == 1
    error_message = "Without secrets_kms_key_arns, the execution role should have no kms:Decrypt statement."
  }
}

run "kms_decrypt_is_limited_to_the_given_keys" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    secrets_kms_key_arns   = ["arn:aws:kms:us-west-2:123456789012:key/11111111-2222-3333-4444-555555555555"]
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.ecs_task_execution_secrets.policy).Statement[1].Resource == ["arn:aws:kms:us-west-2:123456789012:key/11111111-2222-3333-4444-555555555555"]
    error_message = "With secrets_kms_key_arns set, kms:Decrypt should be granted on those keys only."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.ecs_task_execution_secrets.policy).Statement[1].Condition.StringEquals["kms:ViaService"] == [
      "secretsmanager.us-west-2.amazonaws.com",
      "ssm.us-west-2.amazonaws.com",
    ]
    error_message = "kms:Decrypt must stay limited to use through Secrets Manager and SSM."
  }
}

run "cluster_transport_is_encrypted_in_multi_member_mode" {
  command = plan

  # The secret's ARN is only known after apply; pin it so the plan can be checked
  override_resource {
    target          = aws_secretsmanager_secret.cluster_tls[0]
    override_during = plan
    values = {
      arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:qe-test/cluster-tls-AbCdEf"
    }
  }

  override_resource {
    target          = aws_secretsmanager_secret_version.cluster_tls[0]
    override_during = plan
    values = {
      version_id = "11111111-2222-3333-4444-555555555555"
    }
  }

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    cluster_target_size    = 3
  }

  assert {
    condition     = strcontains(local.java_opts_value, "-Dpekko.remote.artery.transport=tls-tcp")
    error_message = "A multi-member cluster should run its cluster transport on tls-tcp by default."
  }

  assert {
    condition     = strcontains(local.java_opts_value, "rotating-keys-engine.ca-cert-file=/run/cluster-tls/ca.crt")
    error_message = "The JVM should be pointed at the PEM files on the shared volume."
  }

  assert {
    condition     = tls_private_key.cluster_node[0].algorithm == "RSA" && tls_private_key.cluster_node[0].rsa_bits == 3072
    error_message = "The node key should be RSA-3072: Pekko's PEM loader accepts RSA only."
  }

  assert {
    condition     = tls_private_key.cluster_ca[0].algorithm == "ECDSA" && tls_private_key.cluster_ca[0].ecdsa_curve == "P384"
    error_message = "The CA key should be ECDSA P-384, so that certificates are signed with SHA-384."
  }

  assert {
    condition = (
      strcontains(local.java_opts_value, "rotating-keys-engine.enabled-algorithms.0=TLS_AES_256_GCM_SHA384") &&
      strcontains(local.java_opts_value, "rotating-keys-engine.protocol=TLSv1.3") &&
      endswith(local.java_opts_value, "-Djdk.tls.namedGroups=secp384r1")
    )
    error_message = "Cluster transport should be limited to TLS 1.3 with AES-256, and use P-384 key exchange."
  }

  assert {
    condition     = tls_self_signed_cert.cluster_ca[0].is_ca_certificate
    error_message = "The module should create a private CA for the cluster."
  }

  assert {
    condition     = contains([for v in aws_ecs_task_definition.main.volume : v.name], "cluster-tls")
    error_message = "The task should have a volume that carries the cluster TLS files between containers."
  }

  assert {
    condition     = local.cluster_tls_main_container_settings.dependsOn == [{ containerName = "cluster-tls-init", condition = "SUCCESS" }]
    error_message = "Quine Enterprise should start only after the init container has written the TLS files."
  }

  assert {
    condition     = local.cluster_tls_main_container_settings.mountPoints[0].readOnly == true
    error_message = "Quine Enterprise should mount the TLS files read-only."
  }

  assert {
    condition     = local.cluster_tls_init_container_definition.essential == false && local.cluster_tls_init_container_definition.image == var.container_image
    error_message = "The init container should be non-essential and reuse the product image."
  }

  assert {
    condition     = [for s in local.cluster_tls_init_container_definition.secrets : s.name] == ["CLUSTER_TLS_KEY", "CLUSTER_TLS_CERT", "CLUSTER_TLS_CA"]
    error_message = "The init container should receive the key, certificate and CA certificate as secrets."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.ecs_task_execution_secrets.policy).Statement[0].Resource == [
      "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf",
      "arn:aws:secretsmanager:us-west-2:123456789012:secret:qe-test/cluster-tls-AbCdEf",
    ]
    error_message = "The execution role should be able to read the cluster TLS secret as well as the license key."
  }

  assert {
    condition     = [for c in jsondecode(aws_ecs_task_definition.main.container_definitions) : c.name] == ["quine-enterprise", "cluster-tls-init", "backend-tls-init"]
    error_message = "The task should run Quine Enterprise and both TLS init containers."
  }

  assert {
    condition = jsondecode(aws_ecs_task_definition.main.container_definitions)[0].dependsOn == [
      { containerName = "cluster-tls-init", condition = "SUCCESS" },
      { containerName = "backend-tls-init", condition = "SUCCESS" },
    ]
    error_message = "Quine Enterprise should wait for both init containers."
  }

  assert {
    condition     = jsondecode(aws_ecs_task_definition.main.container_definitions)[1].secrets[0].valueFrom == "arn:aws:secretsmanager:us-west-2:123456789012:secret:qe-test/cluster-tls-AbCdEf:key::11111111-2222-3333-4444-555555555555"
    error_message = "The init container should read the private key from an exact version of the cluster TLS secret, so that a reissued certificate rolls the service."
  }
}

run "single_member_has_no_cluster_tls" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
  }

  assert {
    condition     = length(tls_private_key.cluster_node) == 0 && length(aws_secretsmanager_secret.cluster_tls) == 0
    error_message = "A single member has no cluster transport, so no key material should be created."
  }

  assert {
    condition     = !contains([for c in jsondecode(aws_ecs_task_definition.main.container_definitions) : c.name], "cluster-tls-init")
    error_message = "A single member should run without the cluster TLS init container."
  }

  assert {
    condition     = !strcontains(local.java_opts_value, "tls-tcp") && !contains([for v in aws_ecs_task_definition.main.volume : v.name], "cluster-tls")
    error_message = "A single member should have no cluster TLS settings."
  }
}

run "cluster_tls_can_be_turned_off" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    cluster_target_size    = 3
    enable_cluster_tls     = false
  }

  assert {
    condition     = length(tls_private_key.cluster_node) == 0 && length(aws_secretsmanager_secret.cluster_tls) == 0
    error_message = "With enable_cluster_tls = false, no key material should be created."
  }

  assert {
    condition     = !contains([for c in jsondecode(aws_ecs_task_definition.main.container_definitions) : c.name], "cluster-tls-init") && !strcontains(local.java_opts_value, "tls-tcp")
    error_message = "With enable_cluster_tls = false, the cluster should run on plain tcp with no init container."
  }
}

run "own_cluster_certificates_are_used_as_is" {
  command = plan

  variables {
    license_key_secret_arn          = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    cluster_target_size             = 3
    create_cluster_tls_certificates = false
    cluster_tls_secret_arn          = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/cluster-tls-AbCdEf"
  }

  assert {
    condition = (
      length(tls_private_key.cluster_ca) == 0 &&
      length(tls_self_signed_cert.cluster_ca) == 0 &&
      length(tls_private_key.cluster_node) == 0 &&
      length(tls_cert_request.cluster_node) == 0 &&
      length(tls_locally_signed_cert.cluster_node) == 0 &&
      length(aws_secretsmanager_secret.cluster_tls) == 0 &&
      length(aws_secretsmanager_secret_version.cluster_tls) == 0
    )
    error_message = "With create_cluster_tls_certificates = false, the module should create no key material and no secret."
  }

  assert {
    condition = jsondecode(aws_ecs_task_definition.main.container_definitions)[1].secrets == [
      { name = "CLUSTER_TLS_KEY", valueFrom = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/cluster-tls-AbCdEf:key::" },
      { name = "CLUSTER_TLS_CERT", valueFrom = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/cluster-tls-AbCdEf:cert::" },
      { name = "CLUSTER_TLS_CA", valueFrom = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/cluster-tls-AbCdEf:ca::" },
    ]
    error_message = "The init container should read the current version of the provided secret."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.ecs_task_execution_secrets.policy).Statement[0].Resource == [
      "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf",
      "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/cluster-tls-AbCdEf",
    ]
    error_message = "The execution role should be able to read exactly the provided secret and the license key."
  }

  assert {
    condition     = strcontains(local.java_opts_value, "-Dpekko.remote.artery.transport=tls-tcp") && [for c in jsondecode(aws_ecs_task_definition.main.container_definitions) : c.name] == ["quine-enterprise", "cluster-tls-init", "backend-tls-init"]
    error_message = "Cluster transport should stay encrypted with provided certificates."
  }
}

run "cluster_tls_secret_arn_needs_create_cluster_tls_certificates_off" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    cluster_target_size    = 3
    cluster_tls_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/cluster-tls-AbCdEf"
  }

  expect_failures = [
    tls_private_key.cluster_ca,
  ]
}

run "own_cluster_certificates_are_required_when_the_module_creates_none" {
  command = plan

  variables {
    license_key_secret_arn          = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    cluster_target_size             = 3
    create_cluster_tls_certificates = false
  }

  expect_failures = [
    aws_ecs_task_definition.main,
  ]
}

run "cluster_secret_created_in_same_configuration" {
  command = plan

  module {
    source = "./tests/fixtures/inline_cluster_secret"
  }
}

run "own_cluster_certificates_are_ignored_without_cluster_tls" {
  command = plan

  variables {
    license_key_secret_arn          = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    cluster_target_size             = 3
    enable_cluster_tls              = false
    create_cluster_tls_certificates = false
    cluster_tls_secret_arn          = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/cluster-tls-AbCdEf"
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.ecs_task_execution_secrets.policy).Statement[0].Resource == ["arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"]
    error_message = "With enable_cluster_tls = false, the task should get no access to the cluster TLS secret."
  }

  assert {
    condition     = !contains([for c in jsondecode(aws_ecs_task_definition.main.container_definitions) : c.name], "cluster-tls-init") && !strcontains(local.java_opts_value, "tls-tcp")
    error_message = "With enable_cluster_tls = false, the cluster should run on plain tcp with no init container."
  }
}

run "own_cluster_certificates_are_ignored_for_a_single_member" {
  command = plan

  variables {
    license_key_secret_arn          = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    create_cluster_tls_certificates = false
    cluster_tls_secret_arn          = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/cluster-tls-AbCdEf"
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.ecs_task_execution_secrets.policy).Statement[0].Resource == ["arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"]
    error_message = "A single member has no cluster transport, so it should get no access to the cluster TLS secret."
  }

  assert {
    condition     = !contains([for c in jsondecode(aws_ecs_task_definition.main.container_definitions) : c.name], "cluster-tls-init")
    error_message = "A single member should run without the cluster TLS init container."
  }
}

run "rejects_malformed_cluster_tls_secret_arn" {
  command = plan

  variables {
    license_key_secret_arn          = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    cluster_target_size             = 3
    create_cluster_tls_certificates = false
    cluster_tls_secret_arn          = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/cluster-tls-AbCdEf:key::"
  }

  expect_failures = [
    var.cluster_tls_secret_arn,
  ]
}

run "backend_is_encrypted_by_default" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
  }

  assert {
    condition     = aws_lb_target_group.main.protocol == "HTTPS" && aws_lb_target_group.main.health_check[0].protocol == "HTTPS"
    error_message = "With HTTPS on, the load balancer should reach the container and check its health over HTTPS."
  }

  assert {
    condition     = aws_lb_target_group.main.name == "qe-test-tls"
    error_message = "The HTTPS target group needs its own name, so that it can replace the HTTP one."
  }

  assert {
    condition     = [for c in jsondecode(aws_ecs_task_definition.main.container_definitions) : c.name] == ["quine-enterprise", "backend-tls-init"]
    error_message = "The task should run Quine Enterprise and the backend TLS init container."
  }

  assert {
    condition     = [for v in aws_ecs_task_definition.main.volume : v.name] == ["backend-tls"]
    error_message = "The task should have a volume that carries the keystore between containers."
  }

  assert {
    condition     = jsondecode(aws_ecs_task_definition.main.container_definitions)[0].dependsOn == [{ containerName = "backend-tls-init", condition = "SUCCESS" }]
    error_message = "Quine Enterprise should start only after the init container has created the keystore."
  }

  assert {
    condition     = jsondecode(aws_ecs_task_definition.main.container_definitions)[0].mountPoints == [{ sourceVolume = "backend-tls", containerPath = "/run/backend-tls", readOnly = true }]
    error_message = "Quine Enterprise should mount the keystore read-only."
  }

  assert {
    condition     = local.backend_tls_init_container_definition.essential == false && local.backend_tls_init_container_definition.image == var.container_image && !can(local.backend_tls_init_container_definition.secrets)
    error_message = "The init container should be non-essential, reuse the product image, and need no secret."
  }

  assert {
    condition     = strcontains(local.backend_tls_init_script, "-keyalg EC -groupname secp384r1 -sigalg SHA384withECDSA") && strcontains(local.backend_tls_init_script, "-storepass:env BACKEND_TLS_PASS")
    error_message = "The keystore should hold an ECDSA P-384 key, and its password should not be on keytool's command line."
  }

  assert {
    condition     = !strcontains(local.java_opts_value, "keyStorePassword")
    error_message = "The keystore password must not appear in JDK_JAVA_OPTIONS."
  }
}

run "backend_tls_can_be_turned_off" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    enable_backend_tls     = false
  }

  assert {
    condition     = aws_lb_target_group.main.protocol == "HTTP" && aws_lb_target_group.main.health_check[0].protocol == "HTTP" && aws_lb_target_group.main.name == "qe-test-tg"
    error_message = "With enable_backend_tls = false, the target group should stay on HTTP under its original name."
  }

  assert {
    condition     = length(jsondecode(aws_ecs_task_definition.main.container_definitions)) == 1 && length(aws_ecs_task_definition.main.volume) == 0
    error_message = "With enable_backend_tls = false, there should be no init container and no volume."
  }

  assert {
    condition     = !can(jsondecode(aws_ecs_task_definition.main.container_definitions)[0].dependsOn) && !can(jsondecode(aws_ecs_task_definition.main.container_definitions)[0].mountPoints)
    error_message = "With no init container, the Quine Enterprise container definition should carry no mounts or dependencies."
  }

  assert {
    condition     = local.java_opts_value == "-Dconfig.override_with_env_vars=true -Dquine.cluster.target-size=1" && jsondecode(aws_ecs_task_definition.main.container_definitions)[0].healthCheck.command[5] == "8080"
    error_message = "With enable_backend_tls = false, the JVM options and the health check port should be unchanged."
  }
}

run "own_backend_certificate_is_used_as_is" {
  command = plan

  variables {
    license_key_secret_arn         = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    create_backend_tls_certificate = false
    backend_tls_secret_arn         = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/backend-tls-AbCdEf"
  }

  assert {
    condition     = !strcontains(jsondecode(aws_ecs_task_definition.main.container_definitions)[1].command[0], "-genkeypair") && strcontains(jsondecode(aws_ecs_task_definition.main.container_definitions)[1].command[0], "-importkeystore")
    error_message = "With create_backend_tls_certificate = false, the init container should import the provided keystore and create no certificate."
  }

  assert {
    condition = jsondecode(aws_ecs_task_definition.main.container_definitions)[1].secrets == [
      { name = "BACKEND_TLS_KEYSTORE", valueFrom = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/backend-tls-AbCdEf:keystore::" },
      { name = "BACKEND_TLS_KEYSTORE_PASSWORD", valueFrom = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/backend-tls-AbCdEf:password::" },
    ]
    error_message = "The init container should read the current version of the provided secret."
  }

  assert {
    condition     = !can(jsondecode(aws_ecs_task_definition.main.container_definitions)[0].secrets[1])
    error_message = "The Quine Enterprise container itself should not receive the provided keystore."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.ecs_task_execution_secrets.policy).Statement[0].Resource == ["arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf", "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/backend-tls-AbCdEf"]
    error_message = "The execution role should be able to read exactly the provided secret and the license key."
  }

  assert {
    condition     = strcontains(local.java_opts_value, "-Djavax.net.ssl.keyStore=/run/backend-tls/web.p12") && endswith(local.java_opts_value, "-Djdk.tls.namedGroups=secp384r1") && aws_lb_target_group.main.protocol == "HTTPS"
    error_message = "The TLS settings should be the same with a provided certificate."
  }
}

run "backend_tls_secret_arn_needs_create_backend_tls_certificate_off" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    backend_tls_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/backend-tls-AbCdEf"
  }

  expect_failures = [
    aws_ecs_task_definition.main,
  ]
}

run "own_backend_certificate_is_required_when_the_module_creates_none" {
  command = plan

  variables {
    license_key_secret_arn         = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    create_backend_tls_certificate = false
  }

  expect_failures = [
    aws_ecs_task_definition.main,
  ]
}

run "backend_secret_created_in_same_configuration" {
  command = plan

  module {
    source = "./tests/fixtures/inline_backend_secret"
  }
}

run "own_backend_certificate_is_ignored_without_backend_tls" {
  command = plan

  variables {
    license_key_secret_arn         = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    enable_backend_tls             = false
    create_backend_tls_certificate = false
    backend_tls_secret_arn         = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/backend-tls-AbCdEf"
  }

  assert {
    condition     = length(jsondecode(aws_ecs_task_definition.main.container_definitions)) == 1 && jsondecode(aws_iam_role_policy.ecs_task_execution_secrets.policy).Statement[0].Resource == ["arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"]
    error_message = "With enable_backend_tls = false, there should be no init container and no access to the backend TLS secret."
  }
}

run "own_backend_certificate_is_ignored_without_https" {
  command = plan

  variables {
    license_key_secret_arn         = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    enable_https                   = false
    create_backend_tls_certificate = false
    backend_tls_secret_arn         = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/backend-tls-AbCdEf"
  }

  assert {
    condition     = length(jsondecode(aws_ecs_task_definition.main.container_definitions)) == 1 && jsondecode(aws_iam_role_policy.ecs_task_execution_secrets.policy).Statement[0].Resource == ["arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"]
    error_message = "With enable_https = false, there should be no init container and no access to the backend TLS secret."
  }
}

run "rejects_malformed_backend_tls_secret_arn" {
  command = plan

  variables {
    license_key_secret_arn         = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    create_backend_tls_certificate = false
    backend_tls_secret_arn         = "arn:aws:secretsmanager:us-west-2:123456789012:secret:own/backend-tls-AbCdEf:keystore::"
  }

  expect_failures = [
    var.backend_tls_secret_arn,
  ]
}

run "jvm_tls_limits_can_be_overridden" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    java_opts              = "-Djdk.tls.namedGroups=secp384r1,secp521r1 -Dhttps.protocols=TLSv1.3,TLSv1.2"
  }

  assert {
    condition     = !strcontains(local.java_opts_value, "-Djdk.tls.namedGroups=secp384r1 ") && !endswith(local.java_opts_value, "-Djdk.tls.namedGroups=secp384r1") && !strcontains(local.java_opts_value, "-Dhttps.protocols=TLSv1.3 ")
    error_message = "JVM-wide TLS settings given in java_opts should not be set a second time by the module."
  }

  assert {
    condition     = strcontains(local.java_opts_value, "-Dhttps.cipherSuites=TLS_AES_256_GCM_SHA384")
    error_message = "A JVM-wide TLS setting that java_opts leaves alone should still be set by the module."
  }
}

run "backend_tls_health_port_must_be_free" {
  command = plan

  variables {
    license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"
    container_port         = 8081
  }

  expect_failures = [aws_ecs_task_definition.main]
}
