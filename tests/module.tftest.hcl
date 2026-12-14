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
  container_image = "thatdot/quine-enterprise:2.2.2"
  domain_name     = "quine-enterprise.example.com"
  hosted_zone_id  = "Z0123456789ABCDEFGHIJ"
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
    ) == ["CMD", "/bin/bash", "-c", "healthcheck", "8080", "/api/v2/system/liveness"]
    error_message = "Container health check should run under bash against the container port and the v2 liveness endpoint."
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
    ]) == "-Dconfig.override_with_env_vars=true -Dquine.cluster.target-size=1"
    error_message = "JDK_JAVA_OPTIONS must enable CONFIG_FORCE_* overrides, and not carry the license key."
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
      strcontains(local.java_opts_value, "-Djdk.tls.namedGroups=secp384r1,")
    )
    error_message = "Cluster transport should be limited to TLS 1.3 with AES-256, and prefer P-384 key exchange."
  }

  assert {
    condition     = tls_self_signed_cert.cluster_ca[0].is_ca_certificate
    error_message = "The module should create a private CA for the cluster."
  }

  assert {
    condition     = [for v in aws_ecs_task_definition.main.volume : v.name] == ["cluster-tls"]
    error_message = "The task should have a volume that carries the TLS files between containers."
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
    condition     = [for c in jsondecode(aws_ecs_task_definition.main.container_definitions) : c.name] == ["quine-enterprise", "cluster-tls-init"]
    error_message = "The task should run Quine Enterprise and the cluster TLS init container."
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
    condition     = length(jsondecode(aws_ecs_task_definition.main.container_definitions)) == 1
    error_message = "A single member should run without the init container."
  }

  assert {
    condition     = !strcontains(local.java_opts_value, "tls-tcp") && length(aws_ecs_task_definition.main.volume) == 0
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
    condition     = length(jsondecode(aws_ecs_task_definition.main.container_definitions)) == 1 && !strcontains(local.java_opts_value, "tls-tcp")
    error_message = "With enable_cluster_tls = false, the cluster should run on plain tcp with no init container."
  }
}
