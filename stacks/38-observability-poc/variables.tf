# --- Where the platform is -------------------------------------------------

variable "platform_state_bucket" {
  description = "Bucket holding the stacks/20-workload state this proof of concept attaches to."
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

# --- What is watched -------------------------------------------------------

variable "log_group_prefix" {
  description = "Log groups starting with this are the application logs. Null means /aws/ecs/<platform prefix>-, which is what the ecs-service module writes."
  type        = string
  default     = null
}

variable "log_group_suffix" {
  description = "Only log groups ending with this are watched, so the ECS Exec and Action Logs groups next to each app are skipped. Empty disables the check."
  type        = string
  default     = "/app"
}

variable "log_groups" {
  description = "An explicit list of log groups to watch instead of discovering them by prefix. Empty means discover."
  type        = list(string)
  default     = []
}

variable "error_pattern" {
  description = "Regular expression a log line must match to be collected (Logs Insights syntax, case-insensitive with (?i)). No forward slashes."
  type        = string
  default     = "(?i)(error|exception|fatal|unhandled|traceback|panic|ECONNREFUSED|ECONNRESET|ETIMEDOUT|ENOTFOUND|out of memory|OOMKilled|segfault|CRITICAL)"

  validation {
    condition     = !strcontains(var.error_pattern, "/")
    error_message = "error_pattern is placed between slashes in the Insights query and cannot contain one."
  }
}

# --- The loop --------------------------------------------------------------

variable "collector_enabled" {
  description = "Kill switch. false keeps everything built and stops the schedule, so nothing is collected and no model is called."
  type        = bool
  default     = true
}

variable "collector_schedule" {
  description = "EventBridge Scheduler expression for the collector. The proposal's cadence is rate(5 minutes): 288 runs a day."
  type        = string
  default     = "rate(5 minutes)"

  validation {
    condition     = can(regex("^(rate|cron)\\(.+\\)$", var.collector_schedule))
    error_message = "collector_schedule must be a rate(...) or cron(...) expression."
  }
}

variable "window_minutes" {
  description = "How far back each run looks. Match the schedule, or lines are seen twice or missed."
  type        = number
  default     = 5

  validation {
    condition     = var.window_minutes >= 1 && var.window_minutes <= 60
    error_message = "window_minutes must be between 1 and 60."
  }
}

variable "overlap_seconds" {
  description = "Extra seconds added before the window, because a log line reaches Logs Insights a little after it is written."
  type        = number
  default     = 60
}

variable "max_lines" {
  description = "Most log lines one run collects across all services; the proposal's bound on prompt size and cost."
  type        = number
  default     = 100

  validation {
    condition     = var.max_lines >= 1 && var.max_lines <= 1000
    error_message = "max_lines must be between 1 and 1000."
  }
}

variable "max_line_chars" {
  description = "Each collected line is cut to this many characters before it reaches the model."
  type        = number
  default     = 400
}

variable "collector_timeout_seconds" {
  description = "Upper bound for one collector run: the Insights query, up to max_model_calls_per_run model calls, and the hand-offs."
  type        = number
  default     = 120
}

# --- The model -------------------------------------------------------------

variable "model_id" {
  description = <<-EOT
    Bedrock model the collector asks first, as an inference profile id. The
    proposal names Claude 3.5 Sonnet v2, which Bedrock no longer offers in
    this account; the default is the current Sonnet. Anthropic models answer
    only once model access has been enabled in the Bedrock console (see the
    README); until then every call falls back to fallback_model_id.
  EOT
  type        = string
  default     = "us.anthropic.claude-sonnet-4-5-20250929-v1:0"
}

variable "fallback_model_id" {
  description = "Model used when model_id cannot answer (no access, throttled, unavailable). Amazon Nova needs no access request. Null disables the fallback."
  type        = string
  default     = "us.amazon.nova-pro-v1:0"
}

variable "max_tokens" {
  description = "Longest answer the model may produce. A finding is a few hundred tokens."
  type        = number
  default     = 1024
}

variable "temperature" {
  description = "Sampling temperature. 0 keeps the same evidence producing the same finding."
  type        = number
  default     = 0
}

variable "top_p" {
  description = "Nucleus sampling. 1 means unset: recent Claude models refuse temperature and top_p together."
  type        = number
  default     = 1
}

variable "max_model_calls_per_run" {
  description = "Most services analysed by the model in one run; the rest wait for the next run."
  type        = number
  default     = 5
}

variable "max_model_calls_per_day" {
  description = "Hard daily ceiling on model calls (UTC day), read back from the collector's own metric. 120 calls of the default Sonnet are about 4 USD."
  type        = number
  default     = 120
}

variable "recurrence_cooldown_minutes" {
  description = "When a service shows the same error shape as its latest alert within this many minutes, the alert's occurrence count is bumped and the model is not asked again."
  type        = number
  default     = 60
}

# --- Guardrail -------------------------------------------------------------

variable "guardrail_name" {
  description = "Name of the Bedrock guardrail. The proposal's name is kept."
  type        = string
  default     = "urbani-dpi-guardrail-v1"
}

variable "guardrail_pii_entities" {
  description = "Personal data and credential types the guardrail masks in the log lines and in the model's answer."
  type        = list(string)
  default = [
    "EMAIL",
    "PHONE",
    "NAME",
    "ADDRESS",
    "USERNAME",
    "PASSWORD",
    "CREDIT_DEBIT_CARD_NUMBER",
    "AWS_ACCESS_KEY",
    "AWS_SECRET_KEY",
  ]
}

# --- Storage ---------------------------------------------------------------

variable "alert_ttl_days" {
  description = "Days an alert stays in the table. 0 keeps everything."
  type        = number
  default     = 90
}

variable "point_in_time_recovery" {
  description = "Continuous backups of the alerts table. Off for a proof of concept."
  type        = bool
  default     = false
}

# --- The API ---------------------------------------------------------------

variable "api_stage_name" {
  description = "Stage name, which is the first path segment of the URL."
  type        = string
  default     = "v1"
}

variable "api_rate_limit" {
  description = "Steady requests per second the dashboard key may make."
  type        = number
  default     = 5
}

variable "api_burst_limit" {
  description = "Burst the dashboard key may make."
  type        = number
  default     = 10
}

variable "api_monthly_quota" {
  description = "Requests per month for the dashboard key. A page polling every 30 seconds all month is about 90 000."
  type        = number
  default     = 100000
}

variable "api_max_window_minutes" {
  description = "Largest minutes= a /logs/latest request may ask for."
  type        = number
  default     = 60
}

variable "api_max_events" {
  description = "Most log events one /logs/latest answer carries."
  type        = number
  default     = 1000
}

# --- Cost and alerting -----------------------------------------------------

variable "poc_budget_usd" {
  description = "Monthly budget for Bedrock, Lambda, DynamoDB and API Gateway in this account; notifies at 50 % and 100 % actual and 100 % forecast. 0 creates no budget."
  type        = number
  default     = 100
}

variable "budget_emails" {
  description = "Addresses to notify on top of the platform alert topic."
  type        = list(string)
  default     = []
}

variable "alarm_on_errors" {
  description = "Raise CloudWatch alarms on the platform alert topic for function errors, a silent collector, a non-empty dead-letter queue and API server errors."
  type        = bool
  default     = true
}

variable "log_retention_days" {
  description = "Retention of the functions' logs. Null inherits the platform's."
  type        = number
  default     = null
}

variable "tags" {
  description = "Extra tags merged into everything this stack creates."
  type        = map(string)
  default     = {}
}
