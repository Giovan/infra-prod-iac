# ---------------------------------------------------------------------------
# One Amplify Hosting app on the UrbaniQA account
#
# Applied once per frontend, with its own state, so one app is never in
# another's plan — the same discipline stacks/30-app uses for ECS apps.
#
#   make amplify-apply APP=support-qa-crm
#
# The build is driven by the repository's amplify.yml (Flutter web -> build/web)
# by default; this stack owns the app shell: repo connection, branch, env vars,
# SPA rewrite, cache headers and tags.
# ---------------------------------------------------------------------------

locals {
  common_tags = merge(var.tags, {
    project     = var.project
    environment = var.environment
    app         = var.app
    managed_by  = "terraform"
    stack       = "50-amplify"
  })
}

module "amplify" {
  source = "../../modules/amplify"

  name       = var.app
  repository = var.repository

  # Set via TF_VAR_amplify_access_token or -var; never committed. Null leaves
  # a console-created connection in place.
  access_token = var.access_token

  platform            = var.platform
  use_repo_build_spec = var.use_repo_build_spec
  build_spec          = var.build_spec

  branch_name              = var.branch_name
  branch_stage             = var.branch_stage
  branch_framework         = var.branch_framework
  enable_branch_auto_build = var.enable_branch_auto_build

  environment_variables        = var.environment_variables
  branch_environment_variables = var.branch_environment_variables

  enable_spa_rewrite = var.enable_spa_rewrite
  custom_rules       = var.custom_rules
  custom_headers     = var.custom_headers

  domain_name        = var.domain_name
  domain_sub_domains = var.domain_sub_domains

  tags = local.common_tags
}
