variable "account_id" {
  description = <<-EOT
    Account this stack builds into, checked against the resolved credentials
    before anything is created. Optional: leave it null to build into whatever
    account the ambient credentials belong to, which is the single-account
    path. Required when assume_role_name is set, since it is half the role ARN.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.account_id == null || can(regex("^[0-9]{12}$", var.account_id))
    error_message = "account_id must be a 12 digit AWS account id, or null."
  }
}

variable "assume_role_name" {
  description = <<-EOT
    Role to assume in the target account, for one set of credentials that builds
    several accounts (OrganizationAccountAccessRole is the usual answer). Null,
    the default, uses the ambient credentials as they are, which is what you
    want when you are pointing this at an account you already have.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.assume_role_name == null || var.account_id != null
    error_message = "assume_role_name needs account_id set: the two are combined into the role ARN to assume."
  }
}

variable "environment" {
  description = "Short environment slug. Becomes the name prefix for every resource."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,14}$", var.environment))
    error_message = "environment must be lowercase alphanumeric with hyphens, 2 to 15 characters."
  }
}

variable "project" {
  description = "Project slug, prefixed to every resource name."
  type        = string
  default     = "urbaniqa"
}

variable "region" {
  description = "Region to build in."
  type        = string
  default     = "us-east-2"
}

# --- Network ---------------------------------------------------------------

variable "vpc_cidr" {
  description = "VPC CIDR. Give each account a distinct range so they can be peered later."
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "Availability zones to spread across."
  type        = number
  default     = 3
}

variable "single_nat_gateway" {
  description = "Share one NAT gateway across all AZs. Saves roughly 65 USD per month per AZ dropped."
  type        = bool
  default     = false
}

variable "enable_interface_endpoints" {
  description = "Create interface VPC endpoints for ECR, logs, Secrets Manager and Session Manager."
  type        = bool
  default     = true
}

variable "interface_endpoint_services" {
  description = <<-EOT
    Which interface endpoints to create when enable_interface_endpoints is on.

    Each one bills per AZ per hour — roughly 7.30 USD per AZ per month in
    us-east-2, before data processing — so the full set across two AZs is
    around 100 USD a month, which is a large fraction of this environment's
    bill. Pick the ones whose traffic you actually want off the NAT path
    rather than taking all of them.

    "secretsmanager" is the one with a security argument rather than a cost
    argument: it is the path database credentials travel, and an endpoint
    keeps that material inside the VPC instead of sending it out through NAT
    to the public endpoint.

    The full set the module supports: ecr.api, ecr.dkr, logs, secretsmanager,
    ssm, ssmmessages, ec2messages.
  EOT
  type        = list(string)
  default     = ["secretsmanager"]
}

variable "secretsmanager_endpoint_account_perimeter" {
  description = <<-EOT
    Attach an endpoint policy to the Secrets Manager endpoint allowing only
    this account's principals to reach only this account's secrets.

    What it stops is a data path, not a permission: without it, anything in
    the VPC can use your endpoint to reach a secret in somebody else's
    account. It does not restrict which of your own secrets your own roles may
    read — that is IAM's job, and the KMS key policy's.
  EOT
  type        = bool
  default     = true
}

# --- Load balancer ---------------------------------------------------------

variable "alb_ingress_preset" {
  description = <<-EOT
    Who may open a connection to the load balancer.

      internet    Anyone. The default, and correct until a hostname is proxied.
      cloudflare  Cloudflare's published IPv4 ranges only. Set this once the
                  hostname is proxied (orange cloud); without it, anyone who
                  resolves the ALB's own name walks straight past the WAF.
      custom      Whatever alb_ingress_cidrs says.

    See ingress-presets.tf for the ranges and how to check they are current.
  EOT
  type        = string
  default     = "internet"

  validation {
    condition     = contains(["internet", "cloudflare", "custom"], var.alb_ingress_preset)
    error_message = "alb_ingress_preset must be internet, cloudflare or custom."
  }
}

variable "alb_ingress_cidrs" {
  description = "Client CIDRs allowed to reach the load balancer. Read only when alb_ingress_preset is custom."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

# --- TLS -------------------------------------------------------------------

variable "certificate_arn" {
  description = "An ACM certificate requested elsewhere, for HTTPS. Null serves plain HTTP. Alternative to create_certificate."
  type        = string
  default     = null
}

variable "create_certificate" {
  description = <<-EOT
    Request a public ACM certificate here, DNS-validated, instead of passing
    one in. Free. See certificate.tf for the two-apply flow: the first apply
    requests it and lists the validation CNAMEs, the second — after those
    exist in Cloudflare — attaches it.
  EOT
  type        = bool
  default     = false

  validation {
    condition     = !var.create_certificate || var.certificate_arn == null
    error_message = "create_certificate and certificate_arn are alternatives: either this stack requests the certificate, or you pass one in."
  }

  validation {
    condition     = !var.create_certificate || var.certificate_domain_name != null
    error_message = "create_certificate needs certificate_domain_name."
  }
}

variable "certificate_domain_name" {
  description = <<-EOT
    Primary name on the certificate. A wildcard such as "*.urbani.io" covers
    every app hostname (auth-qa.urbani.io, checkout-qa.urbani.io, ...) with one
    certificate and no re-validation when an app is added.

    Note what a wildcard on the apex means: this account then holds a
    certificate valid for every urbani.io hostname, production's included.
    A wildcard one label down — "*-qa.urbani.io", giving auth-qa.urbani.io —
    keeps QA's certificate valid for QA only.
  EOT
  type        = string
  default     = null
}

variable "certificate_subject_alternative_names" {
  description = "Further names on the certificate, for example the apex alongside its wildcard."
  type        = list(string)
  default     = []
}

variable "certificate_validation_records_created" {
  description = <<-EOT
    Set true once the validation CNAMEs from `cloudflare_records` exist in
    Cloudflare as DNS-only records. Terraform then waits for the certificate to
    be issued and moves the load balancer to HTTPS. False leaves the
    certificate pending and the load balancer on HTTP.
  EOT
  type        = bool
  default     = false
}

variable "alb_target_ports" {
  description = <<-EOT
    Container ports the shared load balancer may forward to, beyond
    container_port. Apps in stacks/30-app must listen on one of these.

    Owned here rather than by each app stack because a security group rule is
    identified by protocol, port and source: two app stacks both adding
    "egress to the VPC on 8080" would be the same rule twice, and the second
    apply would fail on a duplicate. One list, one owner, no race.

    Adding a port is cheap and reviewable; the tasks are still only reachable
    from the load balancer's security group.
  EOT
  type        = list(number)
  default     = [8080, 3000, 5000, 8000]
}

variable "alb_deletion_protection" {
  description = "Refuse to delete the load balancer through the API."
  type        = bool
  default     = false
}

# --- ECS -------------------------------------------------------------------

variable "task_count" {
  description = "Tasks running behind the load balancer, and the autoscaling floor."
  type        = number
  default     = 10
}

variable "task_min_count" {
  description = <<-EOT
    Autoscaling floor. Null ties it to task_count.

    Worth setting below task_count in an environment that goes quiet, so the
    service can shrink when nothing is asking anything of it and still come up
    at a sensible size.
  EOT
  type        = number
  default     = null
}

variable "task_max_count" {
  description = "Autoscaling ceiling. Also the cost ceiling: the ecs-at-autoscaling-ceiling alarm fires when the service sits here."
  type        = number
  default     = 30
}

variable "container_image" {
  description = "Image the service runs."
  type        = string
  default     = "public.ecr.aws/nginx/nginx:stable-alpine"
}

variable "container_port" {
  description = "Port the container listens on. The target group and ALB egress follow this."
  type        = number
  default     = 80
}

variable "task_cpu" {
  description = "Fargate CPU units per task."
  type        = number
  default     = 512
}

variable "task_memory" {
  description = "Fargate memory per task, in MiB."
  type        = number
  default     = 1024
}

variable "compute_mode" {
  description = <<-EOT
    "ec2" for the production account: Graviton instances behind an ECS capacity
    provider, cheapest once the fleet is busy most of the time.
    "fargate" for development: nothing to patch, priced per task-second, which
    suits an account that idles.
  EOT
  type        = string
  default     = "fargate"

  validation {
    condition     = contains(["fargate", "ec2"], var.compute_mode)
    error_message = "compute_mode must be fargate or ec2."
  }
}

variable "cpu_architecture" {
  description = "X86_64 or ARM64. ARM64 pairs with the Graviton instance types and is roughly 20 percent cheaper."
  type        = string
  default     = "ARM64"
}

variable "fargate_on_demand_base" {
  description = "Tasks pinned to on-demand Fargate before any Spot is used."
  type        = number
  default     = 1
}

variable "fargate_on_demand_weight" {
  description = "On-demand share of the tasks above the base."
  type        = number
  default     = 1
}

variable "fargate_spot_weight" {
  description = "Spot share of the tasks above the base. Raising this relative to the on-demand weight cuts cost."
  type        = number
  default     = 0
}

variable "ec2_instance_types" {
  description = "Instance types the ECS capacity provider may launch, most preferred first."
  type        = list(string)
  default     = ["m7g.large", "m6g.large", "r7g.large"]
}

variable "ec2_ami_ssm_parameter" {
  description = "SSM parameter resolving to the ECS-optimized AMI. Must match cpu_architecture."
  type        = string
  default     = "/aws/service/ecs/optimized-ami/amazon-linux-2023/arm64/recommended/image_id"
}

variable "ec2_min_size" {
  description = "Minimum container instances."
  type        = number
  default     = 2
}

variable "ec2_max_size" {
  description = "Maximum container instances. The real ceiling on how far the service can scale out."
  type        = number
  default     = 10
}

variable "ec2_on_demand_base_capacity" {
  description = "Instances always launched on-demand, surviving any Spot reclaim."
  type        = number
  default     = 1
}

variable "ec2_on_demand_percentage_above_base" {
  description = "Percentage on-demand above the base. 0 makes the rest of the fleet Spot."
  type        = number
  default     = 0
}

variable "ec2_target_capacity" {
  description = "Fleet utilisation the capacity provider targets. Below 100 leaves warm room for deployments."
  type        = number
  default     = 90
}

# --- Cache -----------------------------------------------------------------

variable "enable_cache" {
  description = "Create the Valkey cache."
  type        = bool
  default     = true
}

variable "cache_node_type" {
  description = "Cache node type. cache.t4g.micro is the cheapest usable size."
  type        = string
  default     = "cache.t4g.micro"
}

variable "cache_shards" {
  description = "Shards. Raise this to split the keyspace when one node's memory or CPU is the limit."
  type        = number
  default     = 1
}

variable "cache_replicas_per_shard" {
  description = "Replicas per shard. 0 is cheapest and cannot fail over."
  type        = number
  default     = 1
}

variable "cache_multi_az" {
  description = "Spread replicas across AZs and fail over between them."
  type        = bool
  default     = true
}

variable "cache_snapshot_retention" {
  description = "Days of cache snapshots. 0 disables them."
  type        = number
  default     = 7
}

# --- Kafka -----------------------------------------------------------------

variable "enable_kafka" {
  description = "Create the MSK cluster. This is the single largest line item in a small account."
  type        = bool
  default     = true
}

variable "kafka_version" {
  description = "Kafka version the brokers run."
  type        = string
  default     = "3.6.0"
}

variable "kafka_broker_instance_type" {
  description = "Broker size. kafka.t3.small is the cheapest and is burstable."
  type        = string
  default     = "kafka.t3.small"
}

variable "kafka_brokers_per_az" {
  description = "Brokers per AZ. Total brokers is this multiplied by the AZ count, capped at 3 AZs."
  type        = number
  default     = 1
}

variable "kafka_broker_volume_size" {
  description = "EBS storage per broker in GiB."
  type        = number
  default     = 100
}

variable "health_check_path" {
  description = "Path the target group health check requests."
  type        = string
  default     = "/"
}

# --- Additional load balancers -----------------------------------------------
#
# The default ALB carries the platform's own service and is the one app stacks
# attach to by default. Additional ALBs let production spread apps across
# independent ingress points so a misconfigured rule or a surge on one group
# cannot affect another. Each one gets its own security group, listeners,
# default target group, CloudWatch metrics and DNS name.

variable "additional_albs" {
  description = <<-EOT
    Named load balancers beyond the default one. Each key becomes a name suffix
    and a selectable alb_name in stacks/30-app.

    Every ALB shares the same certificate, ingress preset and deletion
    protection as the default. What differs is the target ports it needs
    egress rules for, since each serves a different set of apps.
  EOT
  type = map(object({
    target_port            = optional(number, 8080)
    additional_target_ports = optional(list(number), [])
    health_check_path      = optional(string, "/")
  }))
  default = {}
}

# --- Databases -------------------------------------------------------------

variable "databases" {
  description = "Postgres instances to create in the isolated data tier."
  type = map(object({
    db_name               = string
    master_username       = optional(string, "postgres")
    instance_class        = optional(string, "db.t4g.medium")
    allocated_storage     = optional(number, 50)
    max_allocated_storage = optional(number, 200)
    multi_az              = optional(bool, true)

    # Null inherits the environment-wide default. Set per instance when the
    # class makes the difference: Performance Insights does not exist on
    # db.t4g.micro/small, so one flag for the whole environment has to be the
    # smallest instance's answer.
    backup_window                = optional(string)
    maintenance_window           = optional(string)
    monitoring_interval          = optional(number)
    performance_insights_enabled = optional(bool)

    # The KMS key Performance Insights writes under. RDS will NOT change this
    # on an existing instance — ModifyDBInstance answers "You can't change your
    # Performance Insights KMS key" — so it is recorded per instance rather
    # than derived. An instance where PI was switched on in the console holds
    # the aws/rds managed key, and the only way to the workload CMK is to
    # disable PI, apply, then re-enable it with the key you want.
    performance_insights_kms_key_id = optional(string)
  }))

  default = {
    primary = {
      db_name = "appdb"
    }
    reporting = {
      db_name = "reportingdb"
    }
  }
}

variable "postgres_version" {
  description = "Postgres major version."
  type        = string
  default     = "16"
}

variable "db_deletion_protection" {
  description = "Refuse to delete the databases through the API."
  type        = bool
  default     = true
}

variable "db_skip_final_snapshot" {
  description = "Skip the final snapshot on destroy. True only for throwaway environments."
  type        = bool
  default     = false
}

variable "db_apply_immediately" {
  description = "Apply instance modifications at once rather than in the maintenance window. A class change restarts the instance either way; this decides when."
  type        = bool
  default     = false
}

variable "db_backup_retention_period" {
  description = "Days of automated backups."
  type        = number
  default     = 14
}

variable "db_performance_insights" {
  description = "Enable Performance Insights. Not supported on db.t4g.micro or db.t4g.small."
  type        = bool
  default     = true
}

# --- Bastion ---------------------------------------------------------------

variable "enable_bastion" {
  description = "Create the infra-team bastion."
  type        = bool
  default     = true
}

variable "bastion_instance_type" {
  description = "Bastion instance type."
  type        = string
  default     = "t4g.micro"
}

# --- Misc ------------------------------------------------------------------

variable "log_retention_days" {
  description = "Retention for the log groups this stack creates."
  type        = number
  default     = 30
}

variable "container_insights" {
  description = "Container Insights on the ECS clusters. The platform's choice, and the default for every app in stacks/30-app; see the ecs-service module for the cost."
  type        = bool
  default     = true
}

variable "enable_ecs_action_logs" {
  description = <<-EOT
    ECS Action Logs on every cluster of this platform: the scheduler's own
    account of each deployment, in /aws/vendedlogs/ecs/action-logs/<cluster>,
    kept for log_retention_days. This stack holds the one CloudWatch Logs
    resource policy the deliveries write under (an account allows ten such
    policies per region, so there is one for all clusters, not one each);
    the apps in stacks/30-app follow this setting through the platform output
    and attach their own delivery on their next apply. The volume is a few
    kilobytes per deployment.
  EOT
  type        = bool
  default     = true
}

variable "enable_service_connect" {
  description = <<-EOT
    One ECS Service Connect namespace for every app of this platform, so an
    app calls another as http://<slug> inside the VPC instead of through its
    public hostname, the NAT gateway and Cloudflare. See service-connect.tf.

    The apps in stacks/30-app follow this through the platform output and
    join on their next apply. A task resolves only the endpoints that existed
    when it started, so once every app has been applied, redeploy them all
    once more (make apps-redeploy) before pointing any URL at the new names.
  EOT
  type        = bool
  default     = false
}

variable "service_connect_port" {
  description = <<-EOT
    Port the Service Connect proxy in every app's task listens on for calls
    from other apps; it forwards them to the app on 127.0.0.1:<container_port>.
    Being a different port from container_port is what keeps load balancer
    traffic off the proxy entirely. One value for the whole platform, so each
    app needs a single security group rule. Must not be a port any app listens
    on itself.
  EOT
  type        = number
  default     = 18080

  validation {
    condition     = var.service_connect_port >= 1024 && var.service_connect_port <= 32767 && !contains(concat([var.container_port], var.alb_target_ports), var.service_connect_port)
    error_message = "service_connect_port must be between 1024 and 32767 (below the ephemeral range) and must not be container_port or one of alb_target_ports, which are the ports the apps themselves listen on."
  }
}

variable "flow_logs_traffic_type" {
  description = "VPC flow log capture: ALL, ACCEPT, or REJECT. REJECT is the biggest ingestion saver for QA."
  type        = string
  default     = "ALL"
}

variable "flow_logs_max_aggregation_interval" {
  description = "VPC flow log aggregation window in seconds: 60 or 600. 600 = ~10x fewer records."
  type        = number
  default     = 60
}

variable "tags" {
  description = "Extra tags applied to every resource in the account."
  type        = map(string)
  default     = {}
}

# --- Workload key ----------------------------------------------------------

variable "kms_key_arn" {
  description = <<-EOT
    ARN of an existing KMS key to use instead of creating one. Null, the
    default, creates a new key with the policy defined in kms.tf. Set this
    when the key already exists — for instance because it was created by
    another process or imported from a previous stack.

    When set, this stack applies the same key policy it would create on a
    new key (via aws_kms_key_policy), so RDS, ElastiCache, Secrets Manager,
    CloudWatch Logs and the alerting services all have the grants they need.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[a-f0-9-]+$", var.kms_key_arn))
    error_message = "kms_key_arn must be a KMS key ARN like arn:aws:kms:us-east-2:123456789012:key/abcd-1234-..., or null."
  }
}

# --- Workload key policy ---------------------------------------------------

variable "kms_administrator_arns" {
  description = <<-EOT
    Principals that may administer the workload key: rotate it, tag it, change
    its policy, schedule its deletion. Empty, the default, gives that to the
    account root, meaning any administrator in the account — so nobody can be
    locked out of the key by a mistake here.

    Naming ARNs removes even that fallback. Do it once you know exactly which
    role runs Terraform, and include a break-glass role; KMS refuses a policy
    under which the caller could no longer change it, so a typo fails the
    apply rather than orphaning the key.
  EOT
  type        = list(string)
  default     = []
}

variable "kms_operator_principal_arns" {
  description = <<-EOT
    Role ARNs, or ArnLike patterns, allowed to use the workload key from
    outside the workload: the client half of an encrypted bastion or ECS Exec
    session, and reading a database credential from a laptop rather than from
    the bastion shell. For Identity Center permission sets use
    kms_operator_permission_sets instead, which builds the pattern for you.

    Empty by default. Without it, `aws secretsmanager get-secret-value` on a
    database credential works from the bastion (whose role is a workload role)
    and nowhere else — which is usually the right shape.
  EOT
  type        = list(string)
  default     = []
}

variable "kms_operator_permission_sets" {
  description = <<-EOT
    Identity Center permission sets whose roles may use the workload key from
    a laptop: the client half of an ECS Exec or bastion session, and reading a
    database credential directly. Names as they appear in Identity Center,
    for example ["UrbaniQA-Developer"]. The provisioned role's path and random
    suffix are matched by pattern, so an entry survives the permission set
    being recreated.

    Anyone listed can read every secret the key protects. In QA that is the
    point of the developer set — ECS Exec does not work without it. In an
    account holding production data, keep it empty and read through the
    bastion.
  EOT
  type        = list(string)
  default     = []
}

# --- Human access: the developer policy ------------------------------------
#
# The permission sets themselves are organization-level and live in
# stacks/45-identity. This is the account-side half: a customer managed policy
# the developer set attaches by name.

variable "create_developer_policy" {
  description = "Create <prefix>-developer, the policy the UrbaniQA-Developer permission set attaches: environment logs, ECS Exec and redeploys on top of ViewOnlyAccess."
  type        = bool
  default     = true
}

variable "developer_may_exec" {
  description = "Let the developer policy open ECS Exec sessions in this environment's containers. A shell in a task can read what that task's role reads, so this is trust with the QA data, not with a log."
  type        = bool
  default     = true
}

variable "developer_may_deploy" {
  description = "Let the developer policy run ecs:UpdateService on this environment's services — the deploy_command every app prints. Without iam:PassRole, so only the task definition Terraform registered can be rolled."
  type        = bool
  default     = true
}

# --- CI access: GitHub Actions through OIDC ---------------------------------
#
# No IAM user, no access key. A workflow presents a token GitHub signed and
# receives an hour of a role whose trust policy names the repository. The
# provider is per account; the roles are per app, in modules/ecs-app.

variable "enable_github_oidc" {
  description = "Register GitHub's OIDC issuer as an identity provider in this account. Grants nothing by itself; a deploy role has to trust it explicitly."
  type        = bool
  default     = true
}

variable "github_organization" {
  description = <<-EOT
    GitHub organization that owns the application repositories, exactly as it
    appears in github.com/<organization>. Every deploy role's trust policy is
    pinned to it, so a repository outside the organization can never assume
    one.

    Null leaves the provider in place with nothing trusting it; an app that
    sets github_repository then fails its plan with a message pointing here.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.github_organization == null || can(regex("^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?$", var.github_organization))
    error_message = "github_organization must be the organization's login name as it appears in the URL: letters, digits and hyphens, no owner prefix, no repository."
  }
}

variable "github_organization_id" {
  description = <<-EOT
    Numeric id of that organization — `gh api orgs/<organization> --jq .id`.
    Optional, recommended. A name can be released and registered again by
    somebody else; the id cannot. When set, each deploy role requires the id
    in the token's subject as well as the name, which needs the repository's
    OIDC subject template to include repository_owner_id. Every app prints
    the one-line command that sets it (make app-output APP=<app>).
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.github_organization_id == null || can(regex("^[0-9]+$", var.github_organization_id))
    error_message = "github_organization_id is numeric — the id, not the name."
  }
}

# --- Account-wide singletons -----------------------------------------------
#
# A handful of things here are per-account rather than per-environment. Running
# two environments in the same account means exactly one of them may own each,
# or the two state files will overwrite each other on every apply.

variable "manage_ecs_account_settings" {
  description = "Manage the account-wide awsvpcTrunking ECS setting. Enable in one environment per account."
  type        = bool
  default     = true
}

variable "manage_account_session_defaults" {
  description = "Manage the account-wide Session Manager default document, so sessions started without naming a document are logged too. Enable in one environment per account."
  type        = bool
  default     = false
}

# --- Bastion access --------------------------------------------------------

variable "session_idle_timeout_minutes" {
  description = "Disconnect an idle bastion session after this many minutes."
  type        = number
  default     = 20
}

variable "session_max_duration_minutes" {
  description = "Hard ceiling on a single bastion session."
  type        = number
  default     = 240
}

variable "create_bastion_operator_policy" {
  description = "Create the IAM policy your humans need to open a logged session. Attach it to whatever role they assume."
  type        = bool
  default     = true
}

variable "enable_bastion_patching" {
  description = "Patch the bastion on a schedule through Patch Manager and report compliance."
  type        = bool
  default     = true
}

variable "bastion_patch_schedule" {
  description = "Cron or rate expression for the bastion patch window, in UTC."
  type        = string
  default     = "cron(0 3 ? * SUN *)"
}

# --- Access logs -----------------------------------------------------------

variable "enable_alb_access_logs" {
  description = "Write load balancer access logs to a bucket this stack creates."
  type        = bool
  default     = true
}

variable "alb_log_delivery_use_elb_account" {
  description = <<-EOT
    True for regions enabled before August 2022, including us-east-2 and
    us-west-2, where ALB delivers logs as a per-region AWS account. Set false in
    a newer region, where delivery uses a service principal instead and the
    lookup this depends on does not resolve.
  EOT
  type        = bool
  default     = true
}

variable "alb_access_logs_retention_days" {
  description = "Days to keep access logs. They are the bulkiest thing this stack writes to S3."
  type        = number
  default     = 90
}

variable "alb_access_logs_transition_days" {
  description = <<-EOT
    Age at which access logs move to STANDARD_IA. Ignored when
    alb_access_logs_retention_days is not longer than this, because S3 requires
    expiration to come after any transition and STANDARD_IA bills a 30-day
    minimum per object either way.
  EOT
  type        = number
  default     = 30
}

variable "alb_access_logs_force_destroy" {
  description = "Allow terraform destroy to empty the access log bucket. True only where losing the request history is acceptable."
  type        = bool
  default     = false
}

# --- Alerting --------------------------------------------------------------

variable "alert_emails" {
  description = <<-EOT
    Addresses subscribed to this environment's alert topic. Every alarm, budget
    threshold and cost anomaly goes there. AWS emails each address a
    confirmation link that a human has to click; until then that address gets
    nothing, and Terraform will still report the subscription as created.
  EOT
  type        = list(string)
  default     = []
}

variable "alarm_thresholds" {
  description = "Per-alarm threshold overrides. See modules/observability/variables.tf for the full set and the defaults."
  type = object({
    alb_5xx_count            = optional(number)
    alb_target_5xx_count     = optional(number)
    alb_p90_latency_seconds  = optional(number)
    ecs_cpu_percent          = optional(number)
    ecs_memory_percent       = optional(number)
    rds_cpu_percent          = optional(number)
    rds_free_storage_percent = optional(number)
    rds_freeable_memory_mb   = optional(number)
    rds_connections          = optional(number)
    rds_cpu_credit_balance   = optional(number)
    docdb_cpu_percent        = optional(number)
    docdb_connections        = optional(number)
    docdb_freeable_memory_mb = optional(number)
    docdb_cache_hit_percent  = optional(number)
    docdb_replica_lag_ms     = optional(number)
    docdb_cpu_credit_balance = optional(number)
    cache_cpu_percent        = optional(number)
    cache_memory_percent     = optional(number)
    cache_evictions          = optional(number)
    kafka_disk_percent       = optional(number)
    kafka_cpu_idle_percent   = optional(number)
    nat_bytes_per_hour       = optional(number)
    app_error_count          = optional(number)
    flow_log_rejects         = optional(number)
  })
  default = {}
}

variable "alarm_evaluation_periods" {
  description = "Five-minute periods a metric must stay bad before an alarm fires."
  type        = number
  default     = 2
}

variable "enable_log_metric_filters" {
  description = "Turn application error lines and sudo use in a bastion session into metrics, and alarm on them."
  type        = bool
  default     = true
}

variable "enable_flow_log_alarm" {
  description = "Also alarm on bursts of rejected flows. Off by default: noisy in any account with a public load balancer."
  type        = bool
  default     = false
}

variable "enable_dashboard" {
  description = "Build a CloudWatch dashboard covering every tier."
  type        = bool
  default     = true
}

# --- Cost guardrails -------------------------------------------------------

variable "enable_cost_guardrails" {
  description = <<-EOT
    Create the monthly budget, the cost anomaly monitor and the estimated-charges
    alarm. These are account-scoped: with two environments in one account, enable
    them in one, or set budget_tag_filter so each budget counts only its own.
  EOT
  type        = bool
  default     = true
}

variable "monthly_budget_usd" {
  description = "Monthly cost budget in USD. The cost table in the README is a reasonable starting point plus headroom."
  type        = number
  default     = 1000
}

variable "budget_forecast_threshold" {
  description = "Percentage of the budget that alerts when the month is forecast to reach it. This is the alert that arrives in time to act."
  type        = number
  default     = 100
}

variable "budget_tag_filter" {
  description = "Restrict the budget to one cost allocation tag, as { key = value }. Requires that tag to be activated for cost allocation in the management account."
  type        = map(string)
  default     = {}
}

variable "enable_cost_anomaly_detection" {
  description = "Watch for per-service spend anomalies, which catch a service tripling while the total stays under budget."
  type        = bool
  default     = true
}

variable "anomaly_impact_threshold_usd" {
  description = "Smallest cost anomaly worth alerting on, in dollars of total impact."
  type        = number
  default     = 50
}

variable "enable_billing_alarm" {
  description = <<-EOT
    Alarm on AWS/Billing EstimatedCharges. Off by default: the metric is only
    published in the account that pays the bill, so in a member account of an
    organization it never has data. The budget and the anomaly monitor do work
    in a member account. Enable this in a standalone or management account, and
    switch billing alerts on in the billing console first.
  EOT
  type        = bool
  default     = false
}

variable "enable_budget_action" {
  description = "Attach a deny policy to budget_action_roles when spend crosses the threshold. The only guardrail here that refuses spend rather than reporting it."
  type        = bool
  default     = false
}

variable "budget_action_roles" {
  description = "Role names the spend brake is attached to. Required when enable_budget_action is true."
  type        = list(string)
  default     = []
}

variable "budget_action_threshold_percent" {
  description = "Percentage of the budget that triggers the spend brake."
  type        = number
  default     = 100
}

variable "budget_action_approval_model" {
  description = "MANUAL asks a human to apply the brake from the console; AUTOMATIC applies it unattended."
  type        = string
  default     = "MANUAL"
}

# --- DocumentDB ------------------------------------------------------------
#
# MongoDB-compatible document store, off by default. It is a cluster rather
# than a single instance, so it is the second largest line this stack can add
# after MSK. The README explains when DynamoDB is the cheaper answer.

variable "enable_documentdb" {
  description = "Create the MongoDB-compatible DocumentDB cluster."
  type        = bool
  default     = false
}

variable "documentdb_version" {
  description = "DocumentDB engine version. 5.0 is wire-compatible with MongoDB 5.0."
  type        = string
  default     = "5.0.0"
}

variable "documentdb_instance_class" {
  description = <<-EOT
    db.serverless bills per capacity unit-hour and falls back to
    documentdb_serverless_min_capacity when idle, which suits a development
    environment. db.t4g.medium is the cheapest provisioned class and wins once
    load is steady.
  EOT
  type        = string
  default     = "db.t4g.medium"
}

variable "documentdb_instance_count" {
  description = "Instances in the cluster. One has nothing to fail over to; two or more spread across AZs."
  type        = number
  default     = 2
}

variable "documentdb_serverless_min_capacity" {
  description = "Minimum capacity units when the class is db.serverless. 0.5 is the AWS floor."
  type        = number
  default     = 0.5
}

variable "documentdb_serverless_max_capacity" {
  description = "Maximum capacity units when the class is db.serverless. This is the cost ceiling."
  type        = number
  default     = 4
}

variable "documentdb_backup_retention_period" {
  description = "Days of automated backups."
  type        = number
  default     = 14
}

variable "documentdb_deletion_protection" {
  description = "Refuse to delete the cluster through the API."
  type        = bool
  default     = true
}

variable "documentdb_skip_final_snapshot" {
  description = "Skip the final snapshot on destroy. True only for throwaway environments."
  type        = bool
  default     = false
}

variable "documentdb_performance_insights" {
  description = "Enable Performance Insights on each instance. Ignored on db.serverless, which does not offer it."
  type        = bool
  default     = true
}

# --- Aurora PostgreSQL -----------------------------------------------------
#
# An Aurora cluster alongside the standalone RDS instances. Aurora's
# shared-storage architecture gives automatic failover, a reader endpoint
# and I/O-optimised storage (aurora-iopt1) with no per-IO charges.

variable "enable_aurora" {
  description = "Create the Aurora PostgreSQL cluster."
  type        = bool
  default     = false
}

variable "aurora_database_name" {
  description = "Default database name inside the Aurora cluster."
  type        = string
  default     = "appdb"
}

variable "aurora_master_username" {
  description = "Master username for the Aurora cluster."
  type        = string
  default     = "postgres"
}

variable "aurora_engine_version" {
  description = "Aurora PostgreSQL version."
  type        = string
  default     = "16"
}

variable "aurora_storage_type" {
  description = "Aurora storage: aurora (standard) or aurora-iopt1 (I/O optimised, no per-IO charges)."
  type        = string
  default     = "aurora-iopt1"
}

variable "aurora_instances" {
  description = <<-EOT
    Aurora instances, keyed by a logical name. promotion_tier controls
    failover priority: tier 0 is promoted first, so it should be the
    largest instance. Example:

      {
        writer        = { instance_class = "db.r8g.2xlarge", promotion_tier = 0, availability_zone = "us-east-2a" }
        reader-medium = { instance_class = "db.t4g.medium",  promotion_tier = 1, availability_zone = "us-east-2b" }
        reader-large  = { instance_class = "db.t4g.large",   promotion_tier = 2, availability_zone = "us-east-2b" }
      }
  EOT
  type = map(object({
    instance_class    = string
    availability_zone = optional(string)
    promotion_tier    = optional(number, 1)

    monitoring_interval          = optional(number)
    performance_insights_enabled = optional(bool)

    performance_insights_kms_key_id = optional(string)
  }))
  default = {}
}

variable "aurora_backup_retention_period" {
  description = "Days of automated Aurora backups (1-35)."
  type        = number
  default     = 7
}

variable "aurora_deletion_protection" {
  description = "Refuse to delete the Aurora cluster through the API."
  type        = bool
  default     = true
}

variable "aurora_skip_final_snapshot" {
  description = "Skip the final snapshot on destroy. Leave false outside throwaway environments."
  type        = bool
  default     = false
}

variable "aurora_apply_immediately" {
  description = "Apply Aurora modifications at once rather than in the maintenance window."
  type        = bool
  default     = false
}

variable "aurora_extra_cluster_parameters" {
  description = "Additional Aurora cluster parameter group settings. Use for DMS/CDC parameters."
  type = map(object({
    value        = string
    apply_method = optional(string, "immediate")
  }))
  default = {}
}

variable "aurora_extra_instance_parameters" {
  description = "Additional Aurora instance parameter group settings."
  type = map(object({
    value        = string
    apply_method = optional(string, "immediate")
  }))
  default = {}
}

# --- Route 53 DNS failover ------------------------------------------------
#
# A warm-standby Route 53 hosted zone that mirrors the Cloudflare records.
# When Cloudflare is down, change the registrar's NS to Route 53's and
# switch alb_ingress_preset to "internet" so the ALBs accept direct traffic.

variable "enable_route53_failover" {
  description = "Create a Route 53 hosted zone with alias records mirroring Cloudflare, as a warm standby."
  type        = bool
  default     = false
}

variable "route53_failover_zone" {
  description = "Domain for the Route 53 failover zone, e.g. urbani.io."
  type        = string
  default     = null
}

variable "route53_failover_records" {
  description = <<-EOT
    Hostname-to-ALB mapping for the Route 53 failover zone. Each key is a
    full hostname; the value is the ALB name ("default", "core", "services",
    "payments", or any key in additional_albs). Example:

      {
        "auth-prod.urbani.io"     = "core"
        "main-prod.urbani.io"     = "core"
        "payments-prod.urbani.io" = "payments"
      }

    Keep this in sync with the Cloudflare records in stacks/50-dns.
  EOT
  type        = map(string)
  default     = {}
}

# --- Honeypot ----------------------------------------------------------------

variable "enable_honeypot" {
  description = "Deploy honeypot infrastructure: WAF tarpit on ALBs, VPC canary instance, and canary credential in Secrets Manager."
  type        = bool
  default     = false
}
