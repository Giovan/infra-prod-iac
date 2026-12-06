# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/stp.tfvars
#   cp backends/example.hcl.example backends/stp.hcl
#   $EDITOR both, then: make app-apply APP=stp
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "stp"

# --- The image. This is the part that changes ------------------------------

container_image = "701179923456.dkr.ecr.us-east-2.amazonaws.com/urbaniqa/stp:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:701179923456:repository/urbaniqa/stp",
]

container_port         = 8080
health_check_path      = "/healthz"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 310

host_headers = ["stp-qa.urbani.io"]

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
  # DB
  PGDATABASE = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGDATABASE::"
  PGHOST     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGHOST::"
  PGPASSWORD = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGPASSWORD::"
  PGPORT     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGPORT::"
  PGRDHOST   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGRDHOST::"
  PGUSER     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGUSER::"

  # Redis: provided by the platform via enable_cache_access = true, which injects
  # REDIS_ENDPOINT, REDIS_PORT, REDIS_USER and REDIS_TLS for the in-VPC Valkey
  # cluster (urbaniqa-qa-valkey) using ElastiCache IAM auth over TLS. The external
  # redis.io secret (qa/UrbaniApp/Redis) was a temporary cross-account fix and has
  # been deleted. Do NOT declare REDIS_* here: REDIS_PORT would collide with the
  # injected env var, and the external host/password no longer exist. The app
  # image is being updated to read REDIS_ENDPOINT + IAM auth.

  # CONFIG
  BALANCING_PERCENTAGE = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSTP/Config-IkPQyM:BALANCING_PERCENTAGE::"
  BANK_CODE            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSTP/Config-IkPQyM:BANK_CODE::"
  CLIENT_URBANI        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSTP/Config-IkPQyM:CLIENT_URBANI::"
  PLACE_CODE           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSTP/Config-IkPQyM:PLACE_CODE::"
  STP_CLABE            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSTP/Config-IkPQyM:STP_CLABE::"
  STP_ENABLE           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSTP/Config-IkPQyM:STP_ENABLE::"
  URBANI_CUSTOMER_URL  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSTP/Config-IkPQyM:URBANI_CUSTOMER_URL::"
  AMOUNT_MIN           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSTP/Config-IkPQyM:AMOUNT_MIN::"
  AMOUNT_MAX           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSTP/Config-IkPQyM:AMOUNT_MAX::"

  # MISC
  FINANCE_TRANSACTION_ORIGIN = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRPM/Misc-4aHrph:FINANCE_TRANSACTION_ORIGIN::"
  HOST                       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRPM/Misc-4aHrph:HOST::"
  MESSAGE_TICKET             = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRPM/Misc-4aHrph:MESSAGE_TICKET::"
  PROVIDER                   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRPM/Misc-4aHrph:PROVIDER::"
  RECHARGE_API_URL           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRPM/Misc-4aHrph:RECHARGE_API_URL::"
  REFERENCE_DATE_TYPE        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRPM/Misc-4aHrph:REFERENCE_DATE_TYPE::"
  REFERENCE_DATE_UNITS       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRPM/Misc-4aHrph:REFERENCE_DATE_UNITS::"
  PREFERRED_SUPPLIER         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRPM/Misc-4aHrph:PREFERRED_SUPPLIER::"
  PERCENTAGE_OF_PREFERENCE   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppRPM/Misc-4aHrph:PERCENTAGE_OF_PREFERENCE::"

  # UrbaniApp Misc
  SECRET          = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSTP/Config-IkPQyM:SECRET::"
  AUTH_EXPIRES    = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:AUTH_EXPIRES::"
  AUTH_SECRET     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:AUTH_SECRET::"
  AUTH_JWT_SECRET = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:AUTH_SECRET::"
  LOG_LEVEL       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:LOG_LEVEL::"
  NODE_ENV        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:NODE_ENV::"
  PORT            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:PORT::"
  TZ              = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:TZ::"

  # Payments
  CONEKTA_KEY        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:CONEKTA_KEY::"
  MERCHANTID         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:MERCHANTID::"
  OPENPAY_PRODUCTION = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:OPENPAY_PRODUCTION::"
  PASSWORD_ECART     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:PASSWORD_ECART::"
  PRIVATE_KEY        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:PRIVATE_KEY::"
  URL_ECART          = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:URL_ECART::"
  USER_ECART         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:USER_ECART::"

  # Crypto
  AES_IV  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Crypto-vnSAlP:AES_IV::"
  AES_KEY = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Crypto-vnSAlP:AES_KEY::"

  # Integrations
  AMQP_URL               = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:AMQP_URL::"
  CASH_PAYMENTS_DELRIO   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_DELRIO::"
  CASH_PAYMENTS_OXXO_CMP = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_OXXO_CMP::"
  CASH_PAYMENTS_RPM      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_RPM::"
  CASH_PAYMENTS_SEVEN    = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_SEVEN::"
  CASH_PAYMENTS_SIX_CMP  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_SIX_CMP::"
  INCT_TC                = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:INCT_TC::"
  SMS_PROVIDER           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:SMS_PROVIDER::"
  URL_APP_DEV            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:URL_APP_DEV::"
  URL_WEBHOOK_EC         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:URL_WEBHOOK_EC::"
  WHATSAPP_PHONE         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:WHATSAPP_PHONE::"
  CASH_BASE_URL          = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:CASH_BASE_URL::"

  PUSH_URL = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppOxxo/Misc-Q9VsT9:PUSH_URL::"
}

# The execution role may resolve exactly these ten secrets and nothing else.
extra_readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Crypto-vnSAlP",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppOxxo/Misc-Q9VsT9",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppSTP/Config-IkPQyM",
]

# --- Secrets this app reads at RUNTIME, with its own task role ---------------
#
# Distinct from everything above. container_secrets and extra_readable_secret_arns
# grant the EXECUTION role, which resolves values once before the process starts.
# src/utils/aws/getSecrets.js calls GetSecretValue from inside the running
# container, which is the TASK role, and that had no Secrets Manager grant at
# all — hence "is not authorized to perform: secretsmanager:GetSecretValue".
readable_secret_prefixes = ["qa/UrbaniApp/"]

# The app also runtime-fetches "afirmeIntegrationSecrets" via getSecrets.js (task
# role). It is a bare, non-prefixed name so readable_secret_prefixes cannot match
# it; readable_secret_arns grants the task role GetSecretValue on this exact ARN.
# (The name does not follow the qa/Urbani... convention — flagged, but it exists
# and the app requests it verbatim.)
readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:afirmeIntegrationSecrets-9LudSD",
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
# creating one. `make app-output APP=stp` then prints the workflow to
# commit. Create a GitHub environment named "qa" with required reviewers; that
# is the manual gate, and the role trusts only jobs running inside it.
#
# github_repository = "stp"

# --- Application configuration --------------------------------------------
#
# The database, cache and Kafka variables are injected automatically in the
# same form the platform's own service receives them. These are the extras.

container_environment = {
  # Inside the VPC through Service Connect. The public
  # https://recharges-qa.urbani.io, still in qa/UrbaniApp/Integrations, went
  # out through the NAT gateway and Cloudflare refused it with a 403.
  URBANI_RECARGAS_BASE_URL = "http://recharges"
}

tags = {
  owner = "stp-team"
}
