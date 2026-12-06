# ---------------------------------------------------------------------------
# Amplify Hosting for a Git-connected web app (e.g. a Flutter web frontend)
#
# One app, one branch. The build spec, SPA rewrite and cache headers live here
# rather than in the console so the app is reproducible: destroy it and apply
# and you get the same thing back, tagged like the rest of the estate.
#
# The build itself is defined by the repository's amplify.yml when present;
# var.build_spec is the fallback the API stores inline. Keeping the source of
# truth in the repo (amplify.yml) is preferred — set var.use_repo_build_spec.
# ---------------------------------------------------------------------------

terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.60, < 7.0"
    }
  }
}

locals {
  # Amplify's SPA fallback: anything that is not a real file is served
  # index.html with a 200, so client-side routes resolve. 404-200 is the
  # status remap Amplify uses for exactly this.
  spa_rewrite = {
    source = "/<*>"
    target = "/index.html"
    status = "404-200"
  }

  custom_rules = concat(
    var.enable_spa_rewrite ? [local.spa_rewrite] : [],
    var.custom_rules,
  )
}

resource "aws_amplify_app" "this" {
  name       = var.name
  repository = var.repository

  # A GitHub personal access/OAuth token authorises the repo connection. It is
  # write-only in the API and never read back, so it does not appear in plans
  # after the first apply. Null leaves an existing connection untouched.
  access_token = var.access_token

  platform = var.platform

  # Inline build spec is the fallback. When the repo ships an amplify.yml,
  # Amplify uses that instead; leaving this null keeps the repo authoritative.
  build_spec = var.use_repo_build_spec ? null : var.build_spec

  enable_branch_auto_build    = var.enable_branch_auto_build
  enable_branch_auto_deletion = var.enable_branch_auto_deletion

  environment_variables = var.environment_variables

  dynamic "custom_rule" {
    for_each = local.custom_rules
    content {
      source = custom_rule.value.source
      target = custom_rule.value.target
      status = custom_rule.value.status
    }
  }

  custom_headers = var.custom_headers

  tags = var.tags
}

resource "aws_amplify_branch" "this" {
  app_id      = aws_amplify_app.this.id
  branch_name = var.branch_name

  # PRODUCTION or otherwise; Amplify calls the primary served branch a
  # "PRODUCTION" stage regardless of environment name.
  stage = var.branch_stage

  enable_auto_build = var.enable_branch_auto_build
  framework         = var.branch_framework

  # Per-branch overrides on top of the app-level variables. A branch value
  # wins over the app value of the same name.
  environment_variables = var.branch_environment_variables

  tags = var.tags
}

# Optional custom domain. Off by default: QA is reachable on the
# *.amplifyapp.com default domain, and a real hostname is a Cloudflare/ACM
# decision made per environment.
resource "aws_amplify_domain_association" "this" {
  count = var.domain_name != null ? 1 : 0

  app_id      = aws_amplify_app.this.id
  domain_name = var.domain_name

  dynamic "sub_domain" {
    for_each = var.domain_sub_domains
    content {
      branch_name = sub_domain.value.branch_name
      prefix      = sub_domain.value.prefix
    }
  }
}
