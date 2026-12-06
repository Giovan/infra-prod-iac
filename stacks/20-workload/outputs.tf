output "account_id" {
  description = "Account this stack built into."
  value       = data.aws_caller_identity.current.account_id
}

output "vpc_id" {
  description = "VPC id."
  value       = module.network.vpc_id
}

output "subnets" {
  description = "Subnet ids per tier."
  value = {
    public = module.network.public_subnet_ids
    app    = module.network.app_subnet_ids
    data   = module.network.data_subnet_ids
  }
}

output "nat_public_ips" {
  description = "Addresses the private tiers egress from. Hand these to third parties that allow-list."
  value       = module.network.nat_public_ips
}

output "application_url" {
  description = "Entry point for the service."
  value       = module.alb.url
}

output "ecs" {
  description = "Cluster and service handles for deployments and ECS Exec."
  value = {
    cluster_name           = module.service.cluster_name
    service_name           = module.service.service_name
    task_count             = var.task_count
    log_group              = module.service.log_group_name
    compute_mode           = module.service.compute_mode
    capacity_provider      = module.service.capacity_provider_name
    autoscaling_group_name = module.service.autoscaling_group_name
  }
}

output "cache" {
  description = "Valkey endpoint and the user the tasks authenticate as."
  value = try({
    endpoint = one(module.cache).endpoint
    port     = one(module.cache).port
    user     = one(module.cache).iam_user_name
    shards   = one(module.cache).shards
  }, null)
}

output "kafka" {
  description = "Kafka bootstrap servers and durability settings."
  value = try({
    bootstrap_brokers   = one(module.kafka).bootstrap_brokers
    port                = one(module.kafka).client_port
    brokers             = one(module.kafka).broker_count
    replication_factor  = one(module.kafka).replication_factor
    min_insync_replicas = one(module.kafka).min_insync_replicas
  }, null)
}

output "documentdb" {
  description = "DocumentDB endpoints and the credential secret ARN. The password stays in Secrets Manager."
  value = var.enable_documentdb ? {
    cluster_identifier = module.documentdb[0].cluster_identifier
    endpoint           = module.documentdb[0].endpoint
    reader_endpoint    = module.documentdb[0].reader_endpoint
    port               = module.documentdb[0].port
    username           = module.documentdb[0].master_username
    secret_arn         = module.documentdb[0].secret_arn
    instances          = module.documentdb[0].instance_count
    serverless         = module.documentdb[0].is_serverless
  } : null
}

output "databases" {
  description = "Endpoints and credential secret ARNs. The passwords stay in Secrets Manager."
  value       = module.databases.instances
}

output "aurora" {
  description = "Aurora PostgreSQL cluster endpoints and credential secret ARN. The password stays in Secrets Manager."
  value = var.enable_aurora ? {
    cluster_identifier = module.aurora[0].cluster_identifier
    cluster_endpoint   = module.aurora[0].cluster_endpoint
    reader_endpoint    = module.aurora[0].reader_endpoint
    port               = module.aurora[0].port
    database_name      = module.aurora[0].database_name
    username           = module.aurora[0].master_username
    secret_arn         = module.aurora[0].secret_arn
    security_group_id  = module.aurora[0].security_group_id
    instances          = module.aurora[0].instances
  } : null
}

output "bastion_instance_id" {
  description = "Bastion instance id for `aws ssm start-session`."
  value       = local.bastion_instance_id
}

output "bastion_access" {
  description = <<-EOT
    Everything needed to reach the data tier as a human, and the IAM policy that
    grants it. Sessions are logged: the shell document streams a transcript to
    the session log group, and each port forwarding document has its remote host
    fixed inside it so a tunnel cannot be repointed elsewhere.
  EOT
  value = local.bastion_instance_id == null ? null : {
    instance_id       = local.bastion_instance_id
    shell_document    = local.bastion_session_document
    forward_documents = local.bastion_forward_documents
    session_log_group = local.bastion_session_log_group
    operator_policy   = local.bastion_operator_policy
    patch_association = local.bastion_patch_association
  }
}

output "connect_commands" {
  description = "Copy-paste commands for the infra team. Each one names a document on purpose: the operator policy refuses a session started with anything else."

  # Everything below reads local.bastion_instance_id, a plain string, rather
  # than indexing the counted module: a bare module.bastion[0] inside the taken
  # branch can still be evaluated when the module has no instances.
  value = local.bastion_instance_id == null ? null : {
    shell        = local.bastion_shell_command
    port_forward = local.port_forward_commands

    read_password = merge(
      {
        for k, db in module.databases.instances : k =>
        "aws secretsmanager get-secret-value --secret-id ${db.secret_arn} --region ${var.region} --query SecretString --output text | jq -r .password"
      },
      var.enable_aurora ? {
        aurora = "aws secretsmanager get-secret-value --secret-id ${module.aurora[0].secret_arn} --region ${var.region} --query SecretString --output text | jq -r .password"
      } : {},
      {
        for arn in module.documentdb[*].secret_arn : "mongodb" =>
        "aws secretsmanager get-secret-value --secret-id ${arn} --region ${var.region} --query SecretString --output text | jq -r .password"
      },
    )

    mongosh = var.enable_documentdb ? {
      mongodb = join(" ", [
        "mongosh --tls --tlsAllowInvalidHostnames",
        "--host 127.0.0.1:37017",
        "--username ${module.documentdb[0].master_username}",
      ])
    } : null

    psql = {
      for i, k in sort(keys(module.databases.instances)) : k => join(" ", [
        "psql \"host=127.0.0.1 port=${15432 + i}",
        "sslmode=require",
        "dbname=${module.databases.instances[k].db_name}",
        "user=${module.databases.instances[k].username}\"",
      ])
    }

    # The same connection, field by field, for pgAdmin, DBeaver, TablePlus and
    # friends. They cannot open the tunnel themselves — it is Session Manager,
    # not SSH — so `make tunnel` stays open in a terminal while they connect.
    gui = {
      for i, k in sort(keys(module.databases.instances)) : k => {
        host     = "127.0.0.1"
        port     = 15432 + i
        database = module.databases.instances[k].db_name
        user     = module.databases.instances[k].username
        ssl_mode = "require"
        password = "read_password.${k} — rotates every 7 days, so do not store it; or create a personal role"
        tunnel   = "make tunnel ENV=${var.environment} DB=${k}"
      }
    }
  }
}

output "monitoring" {
  description = "Where the alarms land, what is watching, and the dashboard that shows the same metrics."
  value = {
    alert_topic_arn             = module.observability.topic_arn
    unconfirmed_email_addresses = module.observability.pending_email_confirmations
    alarm_count                 = module.observability.alarm_count
    dashboard                   = module.observability.dashboard_name
    dashboard_url               = module.observability.dashboard_url
    log_groups = compact([
      module.service.log_group_name,
      module.network.flow_log_group_name,
      local.bastion_session_log_group,
    ])
    alb_access_logs = try(aws_s3_bucket.alb_logs[0].id, null)
  }
}

output "cost_guardrails" {
  description = "The spend controls, and whether each is actually on in this environment."
  value = {
    monthly_budget_usd     = var.enable_cost_guardrails ? var.monthly_budget_usd : null
    budget_name            = module.observability.budget_name
    forecast_alert_percent = var.enable_cost_guardrails ? var.budget_forecast_threshold : null
    anomaly_monitor_arn    = module.observability.cost_anomaly_monitor_arn
    spend_brake_policy     = module.observability.budget_brake_policy_arn
  }
}

output "alarm_names" {
  description = "Every alarm watching this environment."
  value       = module.observability.alarm_names
}

locals {
  # Each database gets its own local port, starting at 15432, so several tunnels
  # can be open side by side — and none of them collides with a Postgres a
  # developer already runs on 5432 (Postgres.app, Docker), which would make the
  # tunnel fail to bind while psql happily connects to the wrong server. The
  # port is the document's default; make tunnel PORT=... overrides it.
  port_forward_commands = {
    for k, doc in local.bastion_forward_documents : k => join(" ", [
      "aws ssm start-session",
      "--target ${local.bastion_instance_id}",
      "--region ${var.region}",
      "--document-name ${doc}",
    ])
  }

  bastion_shell_command = local.bastion_instance_id == null ? null : join(" ", [
    "aws ssm start-session",
    "--target ${local.bastion_instance_id}",
    "--region ${var.region}",
    "--document-name ${local.bastion_session_document}",
  ])
}

# --- Handles for scripting -------------------------------------------------
#
# The Makefile's operations targets read these with `output -raw`, so that
# reaching the bastion or listing alarms needs no arguments beyond ENV.

output "region" {
  description = "Region this environment was built in."
  value       = var.region
}

output "alarm_name_prefix" {
  description = "Prefix every alarm in this environment shares, for describe-alarms --alarm-name-prefix."
  value       = local.name_prefix
}

output "bastion_shell_command" {
  description = "Complete command that opens a logged shell on the bastion."
  value       = local.bastion_shell_command
}

output "bastion_forward_commands" {
  description = "Complete port forwarding command per database, keyed as the databases are."
  value       = local.port_forward_commands
}

# ---------------------------------------------------------------------------
# Platform handles for app stacks
#
# stacks/30-app reads this one output through terraform_remote_state. It is a
# single block on purpose: an app stack should take a dependency on "the
# platform" rather than on nine individually named outputs that each become a
# breaking change when they move.
#
# Everything here is an identifier or an endpoint. No credential is exposed —
# the database entries carry a Secrets Manager ARN, not a password, and an app
# stack still needs IAM permission to resolve it.
# ---------------------------------------------------------------------------

output "platform" {
  description = "Everything an app stack in stacks/30-app needs in order to attach to this environment."

  value = {
    account_id  = data.aws_caller_identity.current.account_id
    region      = var.region
    environment = var.environment
    project     = var.project
    name_prefix = local.name_prefix

    vpc_id          = module.network.vpc_id
    vpc_cidr        = module.network.vpc_cidr
    app_subnet_ids  = module.network.app_subnet_ids
    data_subnet_ids = module.network.data_subnet_ids

    kms_key_arn        = local.kms_key_arn
    log_retention_days = var.log_retention_days
    container_insights = var.container_insights
    alert_topic_arn    = module.observability.topic_arn
    # Apps attach their own Action Logs delivery only once this says so,
    # because the resource policy it writes under is created here.
    ecs_action_logs = local.ecs_action_logs
    # Null until enable_service_connect; an app joins the mesh on its next
    # apply after this is set. See service-connect.tf.
    service_connect = local.service_connect

    alb = {
      arn                = module.alb.arn
      arn_suffix         = module.alb.arn_suffix
      dns_name           = module.alb.dns_name
      zone_id            = module.alb.zone_id
      security_group_id  = module.alb.security_group_id
      http_listener_arn  = module.alb.http_listener_arn
      https_listener_arn = module.alb.https_listener_arn

      # Attach host rules to HTTPS when a certificate exists, since with one
      # the port 80 listener only redirects and a rule there would never
      # forward anything.
      listener_arn = coalesce(module.alb.https_listener_arn, module.alb.http_listener_arn)
      https        = local.https_enabled
      # Tells an app stack whether the ALB still answers the open internet, or
      # only Cloudflare — which decides how its smoke test has to reach it.
      ingress_preset = var.alb_ingress_preset

      # Ports an app may listen on. The app stack checks its container_port
      # against this and fails the plan early rather than building a service
      # the load balancer cannot reach.
      target_ports = distinct(concat([var.container_port], var.alb_target_ports))
    }

    # Named ALBs beyond the default one. Apps select which to attach to by
    # setting alb_name in their tfvars. Each entry has the same shape as the
    # default alb above.
    additional_albs = {
      for key, alb in module.additional_albs : key => {
        arn                = alb.arn
        arn_suffix         = alb.arn_suffix
        dns_name           = alb.dns_name
        zone_id            = alb.zone_id
        security_group_id  = alb.security_group_id
        http_listener_arn  = alb.http_listener_arn
        https_listener_arn = alb.https_listener_arn

        listener_arn   = coalesce(alb.https_listener_arn, alb.http_listener_arn)
        https          = local.https_enabled
        ingress_preset = var.alb_ingress_preset
        target_ports   = distinct(concat(
          [var.additional_albs[key].target_port],
          var.additional_albs[key].additional_target_ports,
        ))
      }
    }

    databases = {
      security_group_id = module.databases.security_group_id
      port              = module.databases.port

      instances = {
        for k, db in module.databases.instances : k => {
          address    = db.address
          port       = db.port
          db_name    = db.db_name
          username   = db.username
          secret_arn = db.secret_arn
        }
      }
    }

    aurora = var.enable_aurora ? {
      cluster_endpoint  = module.aurora[0].cluster_endpoint
      reader_endpoint   = module.aurora[0].reader_endpoint
      port              = module.aurora[0].port
      database_name     = module.aurora[0].database_name
      username          = module.aurora[0].master_username
      secret_arn        = module.aurora[0].secret_arn
      security_group_id = module.aurora[0].security_group_id
    } : null

    cache = try({
      endpoint          = one(module.cache).endpoint
      port              = one(module.cache).port
      user              = one(module.cache).iam_user_name
      security_group_id = one(module.cache).security_group_id
      client_policy_arn = one(module.cache).client_policy_arn
    }, null)

    kafka = try({
      bootstrap_brokers = one(module.kafka).bootstrap_brokers
      port              = one(module.kafka).client_port
      security_group_id = one(module.kafka).security_group_id
      client_policy_arn = one(module.kafka).client_policy_arn
    }, null)

    # CI identity. Null until enable_github_oidc and github_organization are
    # both set; an app that names a github_repository refuses to plan without
    # it, with a message that says so.
    github_oidc = var.enable_github_oidc && var.github_organization != null ? {
      provider_arn    = aws_iam_openid_connect_provider.github[0].arn
      organization    = var.github_organization
      organization_id = var.github_organization_id
    } : null
  }
}

# ---------------------------------------------------------------------------
# Access: humans and CI
# ---------------------------------------------------------------------------

output "access" {
  description = "How humans and CI get in. Nothing here is a credential; the permission sets themselves are in stacks/45-identity, the deploy roles in each app stack."
  value = {
    identity_center = {
      # The developer permission set attaches these by name; both must exist
      # here before stacks/45-identity is applied, or its provisioning into
      # this account fails on a missing policy.
      developer_policy_names       = compact([local.developer_policy_name, local.bastion_operator_policy_name])
      kms_operator_permission_sets = var.kms_operator_permission_sets
    }

    github = var.enable_github_oidc ? {
      provider_arn    = aws_iam_openid_connect_provider.github[0].arn
      organization    = var.github_organization
      organization_id = var.github_organization_id

      next_step = (
        var.github_organization == null
        ? "Set github_organization (and ideally github_organization_id) in envs/qa.tfvars and apply; until then no deploy role can be created."
        : "Set github_repository in an app's tfvars and apply it; make app-output APP=<app> prints the workflow to commit."
      )
    } : null
  }
}

# ---------------------------------------------------------------------------
# Domain, certificate and Cloudflare
# ---------------------------------------------------------------------------

output "certificate" {
  description = "The certificate this stack requested, or null when certificate_arn is passed in or HTTPS is off."
  value = var.create_certificate ? {
    arn      = aws_acm_certificate.this[0].arn
    domain   = aws_acm_certificate.this[0].domain_name
    status   = aws_acm_certificate.this[0].status
    attached = local.certificate_arn != null

    next_step = (
      local.certificate_arn != null
      ? "Attached. Re-apply each app (make app-apply APP=...) so its host rule moves to the HTTPS listener."
      : "Create the cloudflare_records.certificate_validation CNAMEs in Cloudflare as DNS-only, then set certificate_validation_records_created = true and apply again."
    )
  } : null
}

output "cloudflare_records" {
  description = <<-EOT
    Every DNS record this environment needs in Cloudflare. The certificate
    validation CNAMEs must be DNS-only (grey cloud) or validation never
    completes. Each app stack outputs its own hostname record pointing at
    load_balancer.
  EOT
  value = {
    certificate_validation = local.certificate_validation_records
    load_balancer          = module.alb.dns_name
    additional_load_balancers = {
      for key, alb in module.additional_albs : key => alb.dns_name
    }

    notes = compact([
      "Validation CNAMEs: DNS only (grey cloud). A proxied record hides the CNAME value from ACM.",
      "App hostnames: CNAME to load_balancer. Proxied (orange cloud) gives you Cloudflare's WAF and DDoS protection; use SSL/TLS mode Full (strict).",
      var.alb_ingress_preset == "cloudflare"
      ? "alb_ingress_preset is cloudflare: the load balancer answers only Cloudflare. Every hostname must be proxied or it will not resolve to anything reachable."
      : "Once every hostname is proxied, set alb_ingress_preset = \"cloudflare\" so the WAF cannot be bypassed by connecting to the load balancer directly.",
    ])
  }
}

# ---------------------------------------------------------------------------
# Route 53 failover
# ---------------------------------------------------------------------------

output "honeypot" {
  description = "Honeypot infrastructure: WAF tarpit, VPC canary, canary credentials."
  value = var.enable_honeypot ? {
    waf_acl_arn        = module.honeypot[0].waf_acl_arn
    waf_log_group      = module.honeypot[0].waf_log_group
    canary_instance_id = module.honeypot[0].canary_instance_id
    canary_secret_arn  = module.honeypot[0].canary_secret_arn
  } : null
}

output "route53_failover" {
  description = <<-EOT
    The warm-standby Route 53 zone. If Cloudflare goes down:

      1. Point the registrar's NS to these name_servers.
      2. Set alb_ingress_preset = "internet" and apply (the ALBs currently
         accept only Cloudflare IPs).
      3. Reverse both changes once Cloudflare recovers.

    The zone costs $0.50/month and nothing else while idle.
  EOT
  value = var.enable_route53_failover ? {
    zone_id      = aws_route53_zone.failover[0].zone_id
    name_servers = aws_route53_zone.failover[0].name_servers
    domain       = var.route53_failover_zone
    record_count = length(var.route53_failover_records)
  } : null
}
