# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/six.tfvars
#   cp backends/example.hcl.example backends/six.hcl
#   $EDITOR both, then: make app-apply APP=six
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "six"

# --- The image. This is the part that changes ------------------------------

container_image = "701179923456.dkr.ecr.us-east-2.amazonaws.com/urbaniqa/six:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:701179923456:repository/urbaniqa/six",
]

container_port         = 8080
health_check_path      = "/healthz"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 350

host_headers = ["six-qa.urbani.io"]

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
# main is built from urbani_app_node, the same codebase family as auth, and
# reads its configuration from the qa/UrbaniApp/* Secrets Manager groups on
# boot. The execution role resolves each value by JSON key before the process
# starts, so a missing/renamed key fails the deployment rather than the first
# request. The qa/UrbaniApp/* groups are deliberately NOT reachable — they
# hold non-QA endpoints and credentials.
#
# This mirrors stacks/30-app/envs/auth.tfvars. When a group gains a key, add
# the line here; when a whole group is added, add it to
# extra_readable_secret_arns as well.

container_secrets = {
  # qa/UrbaniApp/DB
  DATABASE_URL = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:DATABASE_URL::"

  # StaticDB
  PGDATABASE = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc:STATIC_DB_DATABASE::"
  PGHOST     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc:STATIC_DB_HOST::"
  PGPASSWORD = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc:STATIC_DB_PASSWORD::"
  PGPORT     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc:STATIC_DB_PORT::"
  PGUSER     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc:STATIC_DB_USER::"

  # Redis: provided by the platform via enable_cache_access = true, which injects
  # REDIS_ENDPOINT, REDIS_PORT, REDIS_USER and REDIS_TLS for the in-VPC Valkey
  # cluster (urbaniqa-qa-valkey) using ElastiCache IAM auth over TLS. The external
  # redis.io secret (qa/UrbaniApp/Redis) was a temporary cross-account fix and has
  # been deleted. Do NOT declare REDIS_* here: REDIS_PORT would collide with the
  # injected env var, and the external host/password no longer exist. The app
  # image is being updated to read REDIS_ENDPOINT + IAM auth.

  # Misc
  DEBUG        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Misc-3ehINH:DEBUG::"
  AUTH_EXPIRES = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Misc-3ehINH:AUTH_EXPIRES::"
  AUTH_SECRET  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Misc-3ehINH:AUTH_SECRET::"
  LOG_LEVEL    = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Misc-3ehINH:LOG_LEVEL::"
  NODE_ENV     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Misc-3ehINH:NODE_ENV::"
  PORT         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Misc-3ehINH:PORT::"
  TZ           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Misc-3ehINH:TZ::"

  # SWAGGER
  GENERATE_SWAGGER     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Misc-3ehINH:GENERATE_SWAGGER::"
  SWAGGER_ACCESS_TOKEN = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Misc-3ehINH:SWAGGER_ACCESS_TOKEN::"
  SWAGGER_URL          = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Misc-3ehINH:SWAGGER_URL::"

  # Config
  DEV_TOKEN  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:DEV_TOKEN::"
  QA_TOKEN   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:QA_TOKEN::"
  PROD_TOKEN = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:PROD_TOKEN::"

  PROVIDER       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:PROVIDER::"
  MESSAGE_TICKET = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:MESSAGE_TICKET::"
  PUSH_URL       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:PUSH_URL::"
  DIGIT_SEVEN    = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:DIGIT_SEVEN::"

  DIGITS_SIX            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:DIGITS_SIX::"
  CASH_PAYMENTS_SIX     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:CASH_PAYMENTS_SIX::"
  CASH_PAYMENTS_SIX_CMP = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:CASH_PAYMENTS_SIX_CMP::"
  SFTP_HOST             = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:SFTP_HOST::"
  SFTP_PORT             = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:SFTP_PORT::"
  SFTP_USER             = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M:SFTP_USER::"
}

# The execution role may resolve exactly these ten secrets and nothing else.
extra_readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Config-Gj817M",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSix/Misc-3ehINH",
]

# --- Secrets this app reads at RUNTIME, with its own task role ---------------
#
# Distinct from everything above. container_secrets and extra_readable_secret_arns
# grant the EXECUTION role, which resolves values once before the process starts.
# src/utils/aws/getSecrets.js calls GetSecretValue from inside the running
# container, which is the TASK role, and that had no Secrets Manager grant at
# all — hence "is not authorized to perform: secretsmanager:GetSecretValue".
readable_secret_prefixes = ["qa/UrbaniApp/"]

# --- Hardening -------------------------------------------------------------
#
# Recommended for any image you build yourself. Turn readonly_root_filesystem
# on and add the paths the app genuinely writes to; if it crash-loops on boot,
# the app log group names the path it could not write.

readonly_root_filesystem = true
writable_volumes         = { tmp = "/tmp" }
container_user           = "1000:1000"
drop_linux_capabilities  = ["ALL"]

# Fargate creates the volumes above owned by root, so with container_user set
# the app cannot write to them (EACCES in the log). This chowns each one to
# container_user before the app starts.
chown_writable_volumes = true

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
# creating one. `make app-output APP=six` then prints the workflow to
# commit. Create a GitHub environment named "qa" with required reviewers; that
# is the manual gate, and the role trusts only jobs running inside it.
#
# github_repository = "six"

# --- Application configuration --------------------------------------------
#
# The database, cache and Kafka variables are injected automatically in the
# same form the platform's own service receives them. These are the extras.

container_environment = {
}

tags = {
  owner = "six-team"
}
