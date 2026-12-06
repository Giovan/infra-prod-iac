locals {
  tags = merge(var.tags, { module = "honeypot" })
}

# ---------------------------------------------------------------------------
# WAF — ALB tarpit
#
# Requests that hit paths used by automated scanners (wp-admin, .env, etc.)
# get a fake 200 response with a realistic login page. Every match is logged
# to CloudWatch and triggers an alarm above a threshold. The attacker wastes
# time on a dead end; the team gets early signal.
# ---------------------------------------------------------------------------

resource "aws_wafv2_regex_pattern_set" "honeypot" {
  name        = "${var.name}-honeypot-paths"
  description = "URI patterns that look like common attack targets."
  scope       = "REGIONAL"

  dynamic "regular_expression" {
    for_each = var.honeypot_path_patterns
    content {
      regex_string = regular_expression.value
    }
  }

  tags = local.tags
}

resource "aws_wafv2_web_acl" "honeypot" {
  name        = "${var.name}-honeypot"
  description = "Returns fake responses for known attack paths and logs every hit."
  scope       = "REGIONAL"

  default_action {
    allow {}
  }

  custom_response_body {
    key          = "honeypot"
    content_type = "TEXT_HTML"
    content      = <<-HTML
      <!DOCTYPE html>
      <html lang="en">
      <head><meta charset="utf-8"><title>System Login</title></head>
      <body style="font-family:sans-serif;margin:4em auto;max-width:360px">
        <h2>Administration</h2>
        <form method="POST">
          <label>User<br><input name="user" style="width:100%"></label><br><br>
          <label>Password<br><input type="password" name="pass" style="width:100%"></label><br><br>
          <button type="submit" style="width:100%;padding:.5em">Sign in</button>
        </form>
      </body>
      </html>
    HTML
  }

  rule {
    name     = "honeypot-paths"
    priority = 0

    action {
      block {
        custom_response {
          response_code            = 200
          custom_response_body_key = "honeypot"
        }
      }
    }

    statement {
      regex_pattern_set_reference_statement {
        arn = aws_wafv2_regex_pattern_set.honeypot.arn
        field_to_match {
          uri_path {}
        }
        text_transformation {
          priority = 0
          type     = "LOWERCASE"
        }
      }
    }

    visibility_config {
      sampled_requests_enabled   = true
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.name}-honeypot-paths"
    }
  }

  visibility_config {
    sampled_requests_enabled   = true
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.name}-honeypot-acl"
  }

  tags = local.tags
}

resource "aws_wafv2_web_acl_association" "honeypot" {
  for_each = toset(var.alb_arns)

  resource_arn = each.value
  web_acl_arn  = aws_wafv2_web_acl.honeypot.arn
}

# WAF logs — the log group name MUST start with "aws-waf-logs-" (AWS requirement).
resource "aws_cloudwatch_log_group" "waf" {
  name              = "aws-waf-logs-${var.name}-honeypot"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = local.tags
}

resource "aws_wafv2_web_acl_logging_configuration" "honeypot" {
  log_destination_configs = [aws_cloudwatch_log_group.waf.arn]
  resource_arn            = aws_wafv2_web_acl.honeypot.arn
}
