# --- Identity / account ----------------------------------------------------

variable "account_id" {
  description = "Expected account. The plan fails before creating anything if the credentials resolve elsewhere. Null disables the guard."
  type        = string
  default     = "701179923456"
}

variable "region" {
  description = "Region for the Amplify app."
  type        = string
  default     = "us-east-2"
}

variable "project" {
  description = "Project tag, matching the rest of the estate."
  type        = string
  default     = "urbaniqa"
}

variable "environment" {
  description = "Environment tag."
  type        = string
  default     = "qa"
}

variable "app" {
  description = "Amplify app name / slug, e.g. support-qa-crm."
  type        = string
}

# --- Source -----------------------------------------------------------------

variable "repository" {
  description = "Git repository the app builds from."
  type        = string
}

variable "access_token" {
  description = "GitHub token for the repo connection. Pass via TF_VAR_access_token; never commit. Null leaves an existing connection untouched."
  type        = string
  default     = null
  sensitive   = true
}

# --- Build ------------------------------------------------------------------

variable "platform" {
  description = "WEB (static/SPA) or WEB_COMPUTE (SSR)."
  type        = string
  default     = "WEB"
}

variable "use_repo_build_spec" {
  description = "Keep the repository's amplify.yml authoritative (recommended). False stores build_spec inline instead."
  type        = bool
  default     = true
}

variable "build_spec" {
  description = "Inline build spec, used only when use_repo_build_spec is false."
  type        = string
  default     = null
}

# --- Branch -----------------------------------------------------------------

variable "branch_name" {
  description = "Branch to build and serve."
  type        = string
  default     = "qa"
}

variable "branch_stage" {
  description = "Amplify branch stage."
  type        = string
  default     = "PRODUCTION"
}

variable "branch_framework" {
  description = "Framework label for the branch."
  type        = string
  default     = "Web"
}

variable "enable_branch_auto_build" {
  description = "Rebuild on push to the branch."
  type        = bool
  default     = true
}

# --- Configuration ----------------------------------------------------------

variable "environment_variables" {
  description = "App-level build/runtime environment variables."
  type        = map(string)
  default     = {}
}

variable "branch_environment_variables" {
  description = "Branch-level env vars, overriding app-level ones of the same name."
  type        = map(string)
  default     = {}
}

variable "enable_spa_rewrite" {
  description = "Add the SPA rewrite (/<*> -> /index.html, 404-200)."
  type        = bool
  default     = true
}

variable "custom_rules" {
  description = "Extra Amplify rewrite/redirect rules."
  type = list(object({
    source = string
    target = string
    status = string
  }))
  default = []
}

variable "custom_headers" {
  description = "Amplify customHeaders YAML string."
  type        = string
  default     = ""
}

# --- Custom domain (optional) ----------------------------------------------

variable "domain_name" {
  description = "Custom domain to associate, or null to use only the default *.amplifyapp.com."
  type        = string
  default     = null
}

variable "domain_sub_domains" {
  description = "Subdomain mappings for the custom domain."
  type = list(object({
    branch_name = string
    prefix      = string
  }))
  default = []
}

variable "tags" {
  description = "Extra tags merged into everything this stack creates."
  type        = map(string)
  default     = {}
}
