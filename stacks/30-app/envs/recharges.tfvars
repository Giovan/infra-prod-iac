# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/recharges.tfvars
#   cp backends/example.hcl.example backends/recharges.hcl
#   $EDITOR both, then: make app-apply APP=recharges
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "recharges"

# --- The image. This is the part that changes ------------------------------

container_image = "701179923456.dkr.ecr.us-east-2.amazonaws.com/urbaniqa/recharges:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:701179923456:repository/urbaniqa/recharges",
]

# The recharges NestJS app listens on 3000 (log: "Urbani Recargas API listening
# on port 3000") and does not take a PORT override, so the container port +
# target group + health check must be 3000, not 8080. With 8080 the ALB health
# check hit a port nothing served, tasks were marked unhealthy and the
# deployment circuit breaker rolled back every release. 3000 is in the
# platform's allowed alb_target_ports.
#
# The app has no /healthz route (route map: AppController maps only "GET /",
# plus /urbani, /ecart, /conekta, /mercado-pago). /healthz returned 404 and the
# target stayed unhealthy, so the health check uses "/", the one root GET route
# the app serves.
container_port         = 3000
health_check_path      = "/"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 140

host_headers = ["recharges-qa.urbani.io"]

# --- Sizing ----------------------------------------------------------------
#
# One task, on Fargate Spot at roughly 70% off on-demand. What a reclaim costs
# QA is a minute or two of 503 for this app while ECS places a replacement;
# set fargate_on_demand_base = 1 to pin the task to on-demand for a test run
# that must not be interrupted.

desired_count = 1
min_count     = 1
max_count     = 6
task_cpu      = 512
task_memory   = 1024

fargate_on_demand_base = 0

cpu_architecture = "ARM64" # the image pipelines build amd64 + arm64 under one tag; confirm before the first deploy
# --- What it may reach -----------------------------------------------------
#
# Every line here is a security group rule and a credential grant. An app that
# names nothing reaches nothing, which is the right starting point.

database_access     = ["primary"]
enable_cache_access = true
enable_kafka_access = false

# --- Secrets -----------------------------------------------------------------
#
# recharges reads its configuration from the qa/UrbaniAppRecharges/* Secrets
# Manager groups. This is a DIFFERENT prefix from the other apps' qa/UrbaniApp/*
# — grant this one specifically. Values are injected by the EXECUTION role
# before the process starts (container_secrets below), so a missing/renamed key
# fails the deployment rather than the first request.

readable_secret_prefixes = ["qa/UrbaniAppRecharges/"]

container_secrets = {
  # Misc
  CORS_ORIGIN             = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Misc-bwnvUK:CORS_ORIGIN::"
  AUTH_JWT_SECRET         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Misc-bwnvUK:AUTH_JWT_SECRET::"
  HOST                    = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Misc-bwnvUK:HOST::"
  JWT_SECRET              = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Misc-bwnvUK:JWT_SECRET::"
  VALIDATE_JWT_EXPIRATION = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Misc-bwnvUK:VALIDATE_JWT_EXPIRATION::"
  SWAGGER_DOCS            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Misc-bwnvUK:SWAGGER_DOCS::"
  SWAGGER_TOKEN           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Misc-bwnvUK:SWAGGER_TOKEN::"
  SWAGGER_URL             = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Misc-bwnvUK:SWAGGER_URL::"

  # DB
  DATABASE_URL = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/BD-TO9bVt:DATABASE_URL::"

  # Providers
  CONEKTA_KEY       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Providers-Yukzic:CONEKTA_KEY::"
  CONEKTA_URL       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Providers-Yukzic:CONEKTA_URL::"
  ECART_NOTIFY_URL1 = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Providers-Yukzic:ECART_NOTIFY_URL1::"
  ECART_NOTIFY_URL2 = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Providers-Yukzic:ECART_NOTIFY_URL2::"
  USER_ECART1       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Providers-Yukzic:USER_ECART1::"
  USER_ECART2       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Providers-Yukzic:USER_ECART2::"
  URL_ECART         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Providers-Yukzic:URL_ECART::"
  PASSWORD_ECART1   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Providers-Yukzic:PASSWORD_ECART1::"
  PASSWORD_ECART2   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Providers-Yukzic:PASSWORD_ECART2::"

  # Financial ledger. The balance check and every movement go through the
  # financial service (src/config/config.config.ts). These are the client
  # credentials main already uses (FINANCE_TRANSACTION_API_KEY / _CRYPTO_KEY).
  # FINANCIAL_ENCRYPTION_KEY must be 32 bytes as 64 hex characters.
  FINANCIAL_API_KEY        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/Financial/Transaction-LWNkwX:API_KEY::"
  FINANCIAL_ENCRYPTION_KEY = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/Financial/Transaction-LWNkwX:CRYPTO_KEY::"
}

# The execution role may resolve exactly this secret and nothing else.
extra_readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Misc-bwnvUK",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/Providers-Yukzic",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRecharges/BD-TO9bVt",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/Financial/Transaction-LWNkwX",
]

# --- Hardening -------------------------------------------------------------
#
# Recommended for any image you build yourself. Turn readonly_root_filesystem
# on and add the paths the app genuinely writes to; if it crash-loops on boot,
# the app log group names the path it could not write.

readonly_root_filesystem = true
writable_volumes         = { tmp = "/tmp" }
container_user           = "1000:1000"
drop_linux_capabilities  = ["ALL"]

# Narrow this once you know which external services the app calls. The default
# is the whole internet, which is what a dependency fetch or a third-party API
# needs and is also the least useful setting for containing a compromise.
# egress_cidrs = ["10.30.0.0/16"]

# --- Deploying from GitHub Actions ------------------------------------------
#
# OFF by default, because this account builds its images with CodePipeline
# (tools/ecr-pipelines) rather than GitHub Actions. Uncommenting this without
# first setting github_organization on the platform fails the plan, by design.
#
# Turn it on only if a GitHub Actions workflow should build and deploy this app
# instead. Then: set enable_github_oidc and github_organization in
# stacks/20-workload/envs/qa.tfvars, apply the platform, and uncomment below.
# The app gets a <name>-deploy role a workflow assumes through OIDC — no access
# key anywhere, which is also the only option, since the workload SCP denies
# creating one. `make app-output APP=recharges` then prints the workflow to
# commit. Create a GitHub environment named "qa" with required reviewers; that
# is the manual gate, and the role trusts only jobs running inside it.
#
# github_repository = "recharges"

# --- Application configuration --------------------------------------------
#
# The database, cache and Kafka variables are injected automatically in the
# same form the platform's own service receives them. These are the extras.

container_environment = {
  # Not a secret, so it is set here rather than read from the Misc group: the
  # value is then visible in the plan. "qa" turns on JSON logs at debug level,
  # every request logged, CORS and Swagger (src/main.ts). Defined only here --
  # do not also list it in container_secrets.
  NODE_ENV = "qa"

  # Inside the VPC through Service Connect, like URBANI_RECARGAS_BASE_URL in
  # the callers. The public https://financial-qa.urbani.io would go out through
  # the NAT gateway and Cloudflare.
  FINANCIAL_URL = "http://financial"
}

tags = {
  owner = "recharges-team"
}
