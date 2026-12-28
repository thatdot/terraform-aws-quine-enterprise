# Test fixture: the cluster TLS secret is created in the same configuration as
# the module, so its ARN is unknown at plan time and the module must still plan.

variable "container_image" {
  type = string
}

resource "aws_secretsmanager_secret" "cluster_tls" {
  name = "quine-enterprise-test/cluster-tls"
}

module "quine_enterprise" {
  source = "../../../"

  project_name           = "qe-inline-cluster"
  container_image        = var.container_image
  license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

  alb_ingress_cidr_blocks = ["203.0.113.0/24"]

  domain_name    = "quine-enterprise.example.com"
  hosted_zone_id = "Z0123456789ABCDEFGHIJ"

  cluster_target_size             = 3
  create_cluster_tls_certificates = false
  cluster_tls_secret_arn          = aws_secretsmanager_secret.cluster_tls.arn
}
