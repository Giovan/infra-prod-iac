# --- Where the platform is -------------------------------------------------

variable "platform_state_bucket" {
  description = "Bucket holding the stacks/20-workload state this runner attaches to."
  type        = string
  default     = "urbaniprod-tfstate-562974826616-us-east-2"
}

variable "platform_state_key" {
  description = "Key of the platform state object, matching stacks/20-workload/backends/<env>.hcl."
  type        = string
  default     = "workload/qa/terraform.tfstate"
}

variable "platform_state_region" {
  description = "Region the platform state bucket lives in."
  type        = string
  default     = "us-east-2"
}

# --- When the tests run ----------------------------------------------------

variable "run_on_deployment_events" {
  description = <<-EOT
    Start a run for one app every time one of its ECS deployments completes,
    whatever started the deployment: an image pipeline, `make app-apply`, or a
    force-new-deployment by hand. The pipelines also run the tests as their own
    Test stage, so a pipeline deployment is tested twice; turn this off if that
    second run is unwanted and only Terraform-driven deployments should rely
    on it.
  EOT
  type        = bool
  default     = true
}

variable "schedule_expression" {
  description = "EventBridge schedule for a full run of every app and tier. Null disables it. Default: daily at 11:00 UTC, 05:00 in Monterrey."
  type        = string
  default     = "cron(0 11 * * ? *)"
}

variable "tiers" {
  description = "Tiers a run executes by default: health (target-group paths), public (reads without identity), authenticated (sign-in then reads)."
  type        = string
  default     = "health,public,authenticated"

  validation {
    condition     = can(regex("^(health|public|authenticated)(,(health|public|authenticated))*$", var.tiers))
    error_message = "tiers is a comma-separated subset of health, public, authenticated."
  }
}

# --- Runner ----------------------------------------------------------------

variable "environment_type" {
  description = "CodeBuild environment type. ARM is the cheapest that runs node."
  type        = string
  default     = "ARM_CONTAINER"
}

variable "image" {
  description = "CodeBuild image. Must carry node 20 and python3."
  type        = string
  default     = "aws/codebuild/amazonlinux2-aarch64-standard:3.0"
}

variable "compute_type" {
  description = "CodeBuild compute size. A run is a few dozen HTTP requests; SMALL is enough."
  type        = string
  default     = "BUILD_GENERAL1_SMALL"
}

variable "build_timeout_minutes" {
  description = "Upper bound for one run, newman install included."
  type        = number
  default     = 20
}

variable "newman_version" {
  description = "npm version range of newman installed at the start of each run."
  type        = string
  default     = "6"
}

variable "bundle_prefix" {
  description = "Key prefix under which tests/api is uploaded to the bundle bucket."
  type        = string
  default     = "tests/api"
}

variable "pipeline_artifact_bucket_patterns" {
  description = <<-EOT
    Bucket name patterns of the image pipelines' artifact stores. When a
    pipeline's Test stage starts this project, CodePipeline hands it the
    source artifact as input, and CodeBuild has to be allowed to download it
    even though the tests never read it.
  EOT
  type        = list(string)
  default     = ["urbaniqa-*-pipeline-artifacts-*"]
}

# --- Identities ------------------------------------------------------------

variable "identities_secret_name" {
  description = "Secrets Manager name of the JSON secret holding the QA test identities and the Cloudflare header. Null means <environment>/ci/api-tests."
  type        = string
  default     = null
}

# --- Alerting --------------------------------------------------------------

variable "alarm_on_failure" {
  description = "Raise a CloudWatch alarm on the platform alert topic when a run fails."
  type        = bool
  default     = true
}

variable "log_retention_days" {
  description = "Retention of the runner's build log. Null inherits the platform's."
  type        = number
  default     = null
}

variable "tags" {
  description = "Extra tags merged into everything this stack creates."
  type        = map(string)
  default     = {}
}
