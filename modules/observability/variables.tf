variable "name" {
  description = "Name prefix for the topic, the alarms, the budget and the dashboard."
  type        = string
}

variable "region" {
  description = "Region the monitored resources live in."
  type        = string
}

variable "account_id" {
  description = "Account the monitored resources live in. Used to bound who may publish to the topic."
  type        = string
}

variable "kms_key_arn" {
  description = <<-EOT
    Customer-managed key for the alert topic. The key policy must let
    cloudwatch, budgets and costalerts generate data keys, otherwise those
    services cannot publish and the alarms go nowhere. Null falls back to no
    encryption at rest on the topic, which is worse but always works.
  EOT
  type        = string
  default     = null
}

# --- Where alerts go -------------------------------------------------------

variable "alert_emails" {
  description = <<-EOT
    Addresses subscribed to the alert topic. AWS sends each one a confirmation
    link that a human has to click; until then that address receives nothing.
  EOT
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for e in var.alert_emails : can(regex("^[^@[:space:]]+@[^@[:space:]]+\\.[^@[:space:]]+$", e))])
    error_message = "Every entry in alert_emails must be a valid email address."
  }
}

variable "create_topic" {
  description = "Create the alert topic. False expects existing_topic_arn instead."
  type        = bool
  default     = true
}

variable "existing_topic_arn" {
  description = "Publish to a topic somebody else owns rather than creating one."
  type        = string
  default     = null
}

# --- Cost guardrails -------------------------------------------------------

variable "enable_cost_guardrails" {
  description = <<-EOT
    Create the budget, the cost anomaly monitor and the estimated-charges alarm.
    These are account-scoped rather than environment-scoped: with two
    environments in one account, enable them in exactly one unless you also set
    budget_tag_filter.
  EOT
  type        = bool
  default     = true
}

variable "monthly_budget_usd" {
  description = "Monthly cost budget. The README's cost table is the place to start from."
  type        = number
  default     = 1000
}

variable "budget_actual_thresholds" {
  description = "Percentages of the budget that alert once actually spent."
  type        = list(number)
  default     = [50, 80, 100]
}

variable "budget_forecast_threshold" {
  description = <<-EOT
    Percentage of the budget that alerts when the month is *forecast* to reach
    it. This is the one that catches a price peak while there is still time to
    act; the actual-spend thresholds only confirm it afterwards.
  EOT
  type        = number
  default     = 100
}

variable "budget_tag_filter" {
  description = <<-EOT
    Restrict the budget to one cost allocation tag, as { key = value }. Only
    works once that tag is activated for cost allocation in the management
    account, and reads as zero spend until AWS backfills it, so the default is
    an account-wide budget.
  EOT
  type        = map(string)
  default     = {}

  validation {
    condition     = length(var.budget_tag_filter) <= 1
    error_message = "budget_tag_filter takes at most one tag."
  }
}

variable "enable_cost_anomaly_detection" {
  description = <<-EOT
    Machine-learned per-service spend anomalies, which catch the shape of peak a
    fixed threshold misses: a service that quietly triples while the total stays
    under budget. Needs Cost Explorer enabled for this account.
  EOT
  type        = bool
  default     = true
}

variable "anomaly_impact_threshold_usd" {
  description = "Smallest anomaly worth waking someone for, in dollars of total impact."
  type        = number
  default     = 50
}

variable "enable_billing_alarm" {
  description = <<-EOT
    Alarm on the AWS/Billing EstimatedCharges metric.

    Off by default, because the metric is only published in the account that
    pays the bill. In a member account of an organization somebody else manages,
    consolidated billing means this account never emits it and the alarm sits in
    INSUFFICIENT_DATA forever. Enable it when applying into a standalone or
    management account, and switch billing alerts on in the billing console
    first. The budget and the anomaly monitor work in a member account either
    way, which is why they are the ones left on.
  EOT
  type        = bool
  default     = false
}

variable "enable_budget_action" {
  description = <<-EOT
    Attach a deny policy to budget_action_roles when spend crosses
    budget_action_threshold_percent. With approval_model MANUAL this only asks;
    a human still applies it from the console. It blocks *new* expensive
    resources, not the autoscaling already running, so treat it as a brake
    rather than a circuit breaker.
  EOT
  type        = bool
  default     = false
}

variable "budget_action_roles" {
  description = "Role names the deny policy is attached to when the action fires. Required if enable_budget_action is true."
  type        = list(string)
  default     = []
}

variable "budget_action_threshold_percent" {
  description = "Percentage of the budget that triggers the action."
  type        = number
  default     = 100
}

variable "budget_action_approval_model" {
  description = "MANUAL asks a human to apply the deny policy; AUTOMATIC applies it unattended."
  type        = string
  default     = "MANUAL"

  validation {
    condition     = contains(["MANUAL", "AUTOMATIC"], var.budget_action_approval_model)
    error_message = "budget_action_approval_model must be MANUAL or AUTOMATIC."
  }
}

# --- What to watch ---------------------------------------------------------
#
# Every block below is optional. The module alarms on whatever it is handed and
# stays silent about the rest, so an environment with no Kafka carries no Kafka
# alarms rather than a set that never fires.

variable "alb" {
  description = "Load balancer to watch. arn_suffix and target_group_arn_suffix are the CloudWatch dimensions."
  type = object({
    arn_suffix              = string
    target_group_arn_suffix = string
  })
  default = null
}

variable "ecs" {
  description = <<-EOT
    ECS service to watch. min_tasks and max_tasks are the autoscaling bounds,
    which is what makes a cost-ceiling alarm possible. asg_max_size being
    non-null is what selects EC2 mode, because the autoscaling group's name is
    not known until apply and so cannot decide whether an alarm exists.
    container_insights false means RunningTaskCount does not exist: the two
    task-count alarms and the dashboard panel then read the target group's
    HealthyHostCount through var.alb, and are skipped if that is null too.
  EOT
  type = object({
    cluster_name           = string
    service_name           = string
    log_group_name         = string
    min_tasks              = number
    max_tasks              = number
    container_insights     = optional(bool, true)
    autoscaling_group_name = optional(string)
    asg_max_size           = optional(number)
  })
  default = null
}

variable "databases" {
  description = "Postgres instances to watch, keyed as they are in the workload stack."
  type = map(object({
    identifier        = string
    instance_class    = string
    allocated_storage = number
  }))
  default = {}
}

variable "documentdb" {
  description = <<-EOT
    DocumentDB cluster to watch. instance_count sizes the per-instance alarms
    and must be known at plan time; the identifiers themselves are only used as
    dimensions. instance_class decides whether the CPU-credit alarm applies.
  EOT
  type = object({
    cluster_identifier   = string
    instance_identifiers = list(string)
    instance_count       = number
    instance_class       = string
    has_replicas         = bool
  })
  default = null
}

variable "cache" {
  description = <<-EOT
    Valkey clusters to watch. member_clusters are the ids CloudWatch emits
    against, and ElastiCache only assigns them at create time, so node_count —
    which comes from the shard and replica counts — is what sizes the alarms.
    Pass the object with a plain conditional rather than a try(), or every
    attribute in it arrives unknown and no alarm can be counted.
  EOT
  type = object({
    replication_group_id = string
    member_clusters      = list(string)
    node_count           = number
    has_replicas         = bool
  })
  default = null
}

variable "kafka" {
  description = <<-EOT
    MSK cluster to watch. Per-broker metrics need enhanced_monitoring at
    PER_BROKER or finer. broker_count sizes the per-broker alarms and must be
    known at plan time, so pass it from the broker and AZ counts rather than
    from anything the cluster reports back.
  EOT
  type = object({
    cluster_name       = string
    broker_count       = number
    broker_volume_size = number
  })
  default = null
}

variable "nat_gateway_ids" {
  description = <<-EOT
    NAT gateways to watch for data-processing spikes, which is a cost signal as
    much as a traffic one. The ids themselves are only known after apply; the
    length of the list is what sizes the alarms, so a splat over a counted
    resource works and a filtered or flattened list may not.
  EOT
  type        = list(string)
  default     = []
}

variable "bastion" {
  description = <<-EOT
    Bastion to watch. instance_id is only known after apply, so whether these
    alarms exist is decided by the object being non-null rather than by reading
    it. Given session_log_group, the module also alarms on privilege escalation
    inside a session.
  EOT
  type = object({
    instance_id       = string
    session_log_group = optional(string)
  })
  default = null
}

variable "flow_log_group_name" {
  description = "VPC flow log group, for the rejected-connection metric filter."
  type        = string
  default     = null
}

# --- Thresholds ------------------------------------------------------------

variable "thresholds" {
  description = <<-EOT
    Alarm thresholds, overridable one at a time. The defaults suit the sizes in
    envs/*.tfvars; docs/SCALING.md explains which of these move when the stack
    grows.
  EOT
  type = object({
    alb_5xx_count            = optional(number, 10)
    alb_target_5xx_count     = optional(number, 25)
    alb_p90_latency_seconds  = optional(number, 2)
    ecs_cpu_percent          = optional(number, 85)
    ecs_memory_percent       = optional(number, 85)
    rds_cpu_percent          = optional(number, 80)
    rds_free_storage_percent = optional(number, 15)
    rds_freeable_memory_mb   = optional(number, 256)
    rds_connections          = optional(number, 80)
    rds_cpu_credit_balance   = optional(number, 60)
    docdb_cpu_percent        = optional(number, 80)
    docdb_connections        = optional(number, 400)
    docdb_freeable_memory_mb = optional(number, 256)
    docdb_cache_hit_percent  = optional(number, 90)
    docdb_replica_lag_ms     = optional(number, 10000)
    docdb_cpu_credit_balance = optional(number, 60)
    cache_cpu_percent        = optional(number, 75)
    cache_memory_percent     = optional(number, 80)
    cache_evictions          = optional(number, 1000)
    kafka_disk_percent       = optional(number, 75)
    kafka_cpu_idle_percent   = optional(number, 30)
    nat_bytes_per_hour       = optional(number, 107374182400)
    app_error_count          = optional(number, 25)
    flow_log_rejects         = optional(number, 5000)
  })
  default = {}
}

variable "alarm_evaluation_periods" {
  description = "Periods a metric must stay bad before an alarm fires. Two 5-minute periods filters most single-datapoint noise."
  type        = number
  default     = 2
}

variable "enable_log_metric_filters" {
  description = "Turn application error lines, sudo use in a bastion session, and rejected flows into metrics and alarm on them."
  type        = bool
  default     = true
}

variable "app_error_pattern" {
  description = "CloudWatch Logs filter pattern counted as an application error."
  type        = string
  default     = "?ERROR ?CRITICAL ?FATAL ?Exception ?Traceback"
}

variable "enable_flow_log_alarm" {
  description = "Alarm on bursts of rejected packets. Informative, and noisy in an account that gets scanned."
  type        = bool
  default     = false
}

variable "enable_dashboard" {
  description = "Build a CloudWatch dashboard with the same metrics the alarms watch."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Extra tags merged into every taggable resource."
  type        = map(string)
  default     = {}
}
