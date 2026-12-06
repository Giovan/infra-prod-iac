# ---------------------------------------------------------------------------
# TLS certificate
#
# Optional. The load balancer serves HTTPS the moment it has a certificate;
# this file is one way to get one. The other is to request it elsewhere and
# pass certificate_arn.
#
# Two applies, on purpose. DNS lives in Cloudflare, outside this repo, so
# Terraform cannot complete validation by itself:
#
#   1. create_certificate = true
#        Requests the certificate. The apply finishes with the load balancer
#        still on HTTP and `cloudflare_records` listing the validation CNAMEs.
#
#   2. Create those records in Cloudflare, DNS only (grey cloud).
#        A proxied record answers with Cloudflare's own addresses instead of
#        the CNAME value, and validation never completes.
#
#   3. certificate_validation_records_created = true
#        Terraform waits for ISSUED, then attaches the certificate: HTTPS on
#        443, port 80 redirects. Re-apply each app afterwards so its host rule
#        moves to the HTTPS listener.
#
# A flag rather than one blocking apply, because a pipeline cannot wait for a
# human to paste a record, and an apply that hangs for forty minutes inside
# aws_acm_certificate_validation is indistinguishable from an apply that is
# broken.
# ---------------------------------------------------------------------------

resource "aws_acm_certificate" "this" {
  count = var.create_certificate ? 1 : 0

  domain_name               = var.certificate_domain_name
  subject_alternative_names = var.certificate_subject_alternative_names
  validation_method         = "DNS"

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-certificate" })

  # A certificate a listener is using cannot be deleted, so any change that
  # forces replacement has to bring the new one up first.
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_acm_certificate_validation" "this" {
  count = var.create_certificate && var.certificate_validation_records_created ? 1 : 0

  certificate_arn         = aws_acm_certificate.this[0].arn
  validation_record_fqdns = [for o in aws_acm_certificate.this[0].domain_validation_options : trimsuffix(o.resource_record_name, ".")]

  # Long enough for DNS to propagate once the records exist; short enough that
  # a record that was never created is an error this hour, not next.
  timeouts {
    create = "30m"
  }
}

locals {
  # Known at plan time from variables alone, unlike certificate_arn below,
  # which is only known once the validation resource exists. The load
  # balancer module needs the answer before it can count its listeners.
  https_enabled = var.create_certificate ? var.certificate_validation_records_created : var.certificate_arn != null

  # What the load balancer is actually given. Null keeps it on HTTP, which is
  # the state between the two applies described above.
  certificate_arn = (
    var.create_certificate
    ? (var.certificate_validation_records_created ? aws_acm_certificate_validation.this[0].certificate_arn : null)
    : var.certificate_arn
  )

  # A wildcard and its apex share one validation record; distinct() collapses
  # the duplicate ACM reports for them.
  certificate_validation_records = var.create_certificate ? distinct([
    for o in aws_acm_certificate.this[0].domain_validation_options : {
      name  = trimsuffix(o.resource_record_name, ".")
      type  = o.resource_record_type
      value = trimsuffix(o.resource_record_value, ".")
      proxy = "DNS only"
    }
  ]) : []
}
