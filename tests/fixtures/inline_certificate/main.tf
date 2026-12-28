# Test fixture: the certificate is created in the same configuration as the
# module, so its ARN is unknown at plan time and the module must still plan.

variable "container_image" {
  type = string
}

resource "aws_acm_certificate" "own" {
  domain_name       = "quine-enterprise.example.com"
  validation_method = "DNS"
}

module "quine_enterprise" {
  source = "../../../"

  project_name           = "qe-inline-cert"
  container_image        = var.container_image
  license_key_secret_arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:quine-enterprise/license-key-AbCdEf"

  alb_ingress_cidr_blocks = ["203.0.113.0/24"]

  create_certificate = false
  certificate_arn    = aws_acm_certificate.own.arn
}
