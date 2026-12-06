# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/static-cdd.tfvars
#   cp backends/example.hcl.example backends/static-cdd.hcl
#   $EDITOR both, then: make app-apply APP=static-cdd
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "static-cdd"

# --- The image. This is the part that changes ------------------------------

container_image = "701179923456.dkr.ecr.us-east-2.amazonaws.com/urbaniqa/static-cdd:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:701179923456:repository/urbaniqa/static-cdd",
]

container_port         = 8080
health_check_path      = "/health"            # internal/app/server.go registers "/" and "/health"; there is no /healthz
container_health_check = { runtime = "wget" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 160 # auth=100, main=110, support=120, info=130, recharges=140, static=150; see stacks/30-app/README.md

host_headers = ["static-cdd-qa.urbani.io"]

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

cpu_architecture = "ARM64" # urbaniqa/static-cdd:latest is an OCI index carrying linux/amd64 and linux/arm64 — verified
# --- What it may reach -----------------------------------------------------
#
# Every line here is a security group rule and a credential grant. An app that
# names nothing reaches nothing, which is the right starting point.

# Network reachability only. The credentials do NOT come from the platform's
# injected PG* variables — this app ignores its process environment entirely
# (see below) and reads DB_HOST/DB_USER/DB_PASSWORD from its own secret group.
database_access = ["primary"]

# The app's Redis settings live in qa/urbani-static-cdd/redis, pointed at the
# platform Valkey (urbaniqa-qa-valkey). enable_cache_access is what adds this
# app's task SG to the Valkey ingress, grants elasticache:Connect on the cache
# and its IAM user to the task role, and injects REDIS_ENDPOINT/REDIS_PORT/
# REDIS_USER/REDIS_TLS. Without it the task times out at TCP (dial ...:6379
# i/o timeout), which is the SG gap.
#
# The platform Valkey only accepts ElastiCache IAM auth: there is no password,
# and a client that sends none is refused with "NOAUTH Authentication
# required". Since 2026-09-30 the image mints an IAM token per connection when
# REDIS_IAM_AUTH is true (internal/platform/cache/elasticache_iam.go); the two
# switches for it sit in container_environment below and REDIS_USER arrives
# from the platform. In that mode whatever userinfo REDIS_ADDR in the secret
# carries is ignored, and the address should be the primary endpoint
# (master.urbaniqa-qa-valkey...), not a node's.
enable_cache_access = true
enable_kafka_access = false

# --- Secrets -----------------------------------------------------------------
#
# This app is the "fetches its own configuration" case, and it is the only one
# here that is. container_secrets stays empty on purpose: the task definition
# injects nothing, and the process reads three groups itself at startup with
# the TASK role — which is why the grant is a prefix rather than a list of
# ARNs, and why the execution role gets no Secrets Manager access at all.
#
#   qa/urbani-static-cdd/misc    PORT, SERVICE_NAME, LOG_LEVEL,
#                                API_KEY_HASH_SECRET, AUTH_JWT_SECRET
#   qa/urbani-static-cdd/DB      DB_HOST, DB_PORT, DB_USER, DB_PASSWORD,
#                                DB_NAME, DB_SSL_MODE
#   qa/urbani-static-cdd/redis   REDIS_ENABLED, REDIS_ADDR, REDIS_DB, REDIS_TLS
#                                (REDIS_PASSWORD is ignored under IAM auth)
#
# All three are required: internal/platform/config/secrets.go fetches them in
# that order and fails startup if any one is missing. Each is a flat JSON
# object of strings — a nested object or a bare number is rejected — and a key
# appearing in two groups aborts the boot rather than resolving by precedence.

readable_secret_prefixes = ["qa/urbani-static-cdd/"]

# --- Hardening -------------------------------------------------------------
#
# Recommended for any image you build yourself. Turn readonly_root_filesystem
# on and add the paths the app genuinely writes to; if it crash-loops on boot,
# the app log group names the path it could not write.

readonly_root_filesystem = true
writable_volumes         = { tmp = "/tmp" }
container_user           = "10001:10001" # matches USER in the image's Dockerfile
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
# creating one. `make app-output APP=static-cdd` then prints the workflow to
# commit. Create a GitHub environment named "qa" with required reviewers; that
# is the manual gate, and the role trusts only jobs running inside it.
#
# github_repository = "static-cdd"

# --- Application configuration --------------------------------------------
#
# The four bootstrap values and the Redis IAM switches, nothing else. The
# module still injects its usual APP, ENVIRONMENT, AWS_REGION and PRIMARY_DB_*
# on top of these; this app ignores every one of them, because with
# CONFIG_SOURCE=aws the process environment is NOT consulted for application
# config. Adding LOG_LEVEL here does nothing — the value has to be in the misc
# group above. The exceptions are SWAGGER_TOKEN and the three Redis IAM keys
# (envOverridableKeys in the config loader), and a value in a secret still
# wins over any of them.
#
# AWS_REGION is also derived by the module from the platform region, to the
# same value. It is repeated here because the app treats it as required
# bootstrap, and a reader should not have to know the module to see that.
#
# APP_ENV is required, not optional — startup fails with "APP_ENV is required
# when CONFIG_SOURCE=aws" without it.
#
# It must be one of local, dev, development, staging, prod, production: the
# app's Validate() rejects anything else, and "qa" is not on the list. staging
# is the honest mapping for a shared pre-production environment — it is the
# only non-prod value that is neither a laptop nor a developer sandbox, and it
# stays clear of the prod-only branch that refuses DB_HOST=localhost. Change it
# to "dev" if this environment should log and behave as a sandbox instead;
# nothing else depends on the value.
#
# AWS_SECRETS_BASE_PATH would otherwise default to "<APP_ENV>/urbani-static-cdd",
# which with APP_ENV=staging would look for staging/... — the wrong path. This
# is exactly why it is set explicitly: the secrets are under qa/, the app's
# notion of the environment is staging, and the two are allowed to differ.

container_environment = {
  CONFIG_SOURCE         = "aws"
  APP_ENV               = "qa"
  AWS_REGION            = "us-east-2"
  AWS_SECRETS_BASE_PATH = "qa/urbani-static-cdd"

  # ElastiCache IAM auth against the platform Valkey. With REDIS_USER, which
  # enable_cache_access injects, these are the only Redis keys the app reads
  # from its environment.
  REDIS_IAM_AUTH       = "true"
  REDIS_IAM_CACHE_NAME = "urbaniqa-qa-valkey"
}

tags = {
  owner = "static-cdd-team"
}
