variable "name" {
  description = "Amplify app name, e.g. support-qa-crm."
  type        = string
}

variable "repository" {
  description = "Git repository URL the app builds from, e.g. https://github.com/Urbani-App/Flutter-CRM."
  type        = string
}

variable "access_token" {
  description = <<-EOT
    GitHub token authorising the repository connection. Write-only in the API
    and never read back, so it does not reappear in later plans. Null leaves an
    existing connection untouched — useful when the app was first connected in
    the console and the token should not be rotated by Terraform.
  EOT
  type        = string
  default     = null
  sensitive   = true
}

variable "platform" {
  description = "WEB for a static/SPA site, WEB_COMPUTE for SSR."
  type        = string
  default     = "WEB"

  validation {
    condition     = contains(["WEB", "WEB_COMPUTE"], var.platform)
    error_message = "platform must be WEB or WEB_COMPUTE."
  }
}

variable "use_repo_build_spec" {
  description = "When true, the repository's amplify.yml is authoritative and no inline build spec is stored. When false, var.build_spec is stored on the app."
  type        = bool
  default     = true
}

variable "build_spec" {
  description = "Inline build spec used only when use_repo_build_spec is false."
  type        = string
  default     = null
}

variable "branch_name" {
  description = "Branch to build and serve, e.g. qa."
  type        = string
}

variable "branch_stage" {
  description = "Amplify branch stage: PRODUCTION, BETA, DEVELOPMENT, EXPERIMENTAL, PULL_REQUEST."
  type        = string
  default     = "PRODUCTION"
}

variable "branch_framework" {
  description = "Framework label for the branch. 'Web' for a generic web build."
  type        = string
  default     = "Web"
}

variable "enable_branch_auto_build" {
  description = "Rebuild the branch automatically on push."
  type        = bool
  default     = true
}

variable "enable_branch_auto_deletion" {
  description = "Delete Amplify branches when their Git branch is deleted."
  type        = bool
  default     = false
}

variable "environment_variables" {
  description = "App-level environment variables, available to the build. e.g. { API_BASE_URL = \"https://support-qa.urbani.io\" }."
  type        = map(string)
  default     = {}
}

variable "branch_environment_variables" {
  description = "Branch-level environment variables. Override app-level values of the same name."
  type        = map(string)
  default     = {}
}

variable "enable_spa_rewrite" {
  description = "Add the single-page-app rewrite (/<*> -> /index.html, 404-200) so client-side routes resolve. Required for Flutter/React/Angular SPAs."
  type        = bool
  default     = true
}

variable "custom_rules" {
  description = "Additional Amplify rewrite/redirect rules, applied after the SPA rewrite."
  type = list(object({
    source = string
    target = string
    status = string
  }))
  default = []
}

variable "custom_headers" {
  description = "Amplify customHeaders YAML string, e.g. no-cache headers for Flutter web entry files. Empty for none."
  type        = string
  default     = ""
}

variable "domain_name" {
  description = "Optional custom domain to associate, e.g. support-qa.urbani.io. Null keeps the default *.amplifyapp.com only."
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
  description = "Tags applied to the app and branch."
  type        = map(string)
  default     = {}
}
