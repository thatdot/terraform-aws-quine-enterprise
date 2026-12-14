# -----------------------------------------------------------------------------
# HTTPS Certificate and DNS
# -----------------------------------------------------------------------------
# HTTPS is on by default. The module issues an ACM certificate for domain_name
# and validates it through Route53, unless create_certificate is false and the
# caller passes certificate_arn. The choice is an explicit flag, not "is
# certificate_arn null", so that a certificate created in the same configuration
# (its ARN unknown until apply) can still be planned.
# -----------------------------------------------------------------------------

locals {
  # Issue a certificate unless HTTPS is off or the caller brings their own
  create_certificate = var.enable_https && var.create_certificate

  # Create the alias record whenever the caller names a domain and its zone
  create_dns_record = var.domain_name != null && var.hosted_zone_id != null

  # The validated certificate, so the listener waits for validation to finish
  certificate_arn = (
    !var.enable_https ? null :
    local.create_certificate ? aws_acm_certificate_validation.this[0].certificate_arn :
    var.certificate_arn
  )
}

# ACM issues RSA 2048 unless told otherwise. A load balancer cannot serve a
# post-quantum (ML-DSA) certificate, so P-384 is the strongest option here.
resource "aws_acm_certificate" "this" {
  count = local.create_certificate ? 1 : 0

  domain_name       = var.domain_name
  validation_method = "DNS"
  key_algorithm     = "EC_secp384r1"

  tags = merge(
    local.common_tags,
    {
      Name = "${var.project_name}-certificate"
    }
  )

  lifecycle {
    create_before_destroy = true

    precondition {
      condition     = var.domain_name != null && var.hosted_zone_id != null
      error_message = "HTTPS is on by default and needs a certificate. Set domain_name and hosted_zone_id so the module can issue one, or set create_certificate = false and certificate_arn to use your own, or set enable_https = false to serve plain HTTP."
    }

    precondition {
      condition     = var.certificate_arn == null
      error_message = "certificate_arn is set, but the module is also issuing a certificate. Set create_certificate = false to use your own certificate."
    }
  }
}

# Route53 record for ACM certificate DNS validation
resource "aws_route53_record" "cert_validation" {
  count = local.create_certificate ? 1 : 0

  allow_overwrite = true
  zone_id         = var.hosted_zone_id
  name            = tolist(aws_acm_certificate.this[0].domain_validation_options)[0].resource_record_name
  type            = tolist(aws_acm_certificate.this[0].domain_validation_options)[0].resource_record_type
  records         = [tolist(aws_acm_certificate.this[0].domain_validation_options)[0].resource_record_value]
  ttl             = 60
}

# Wait for certificate validation to complete
resource "aws_acm_certificate_validation" "this" {
  count = local.create_certificate ? 1 : 0

  certificate_arn         = aws_acm_certificate.this[0].arn
  validation_record_fqdns = [aws_route53_record.cert_validation[0].fqdn]
}

# Alias record pointing the domain at the ALB
resource "aws_route53_record" "alb_alias" {
  count = local.create_dns_record ? 1 : 0

  zone_id = var.hosted_zone_id
  name    = var.domain_name
  type    = "A"

  alias {
    name                   = aws_lb.main.dns_name
    zone_id                = aws_lb.main.zone_id
    evaluate_target_health = true
  }
}
