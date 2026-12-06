# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/payments.tfvars
#   cp backends/example.hcl.example backends/payments.hcl
#   $EDITOR both, then: make app-apply APP=payments
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "payments"

# --- The image. This is the part that changes ------------------------------

container_image = "701179923456.dkr.ecr.us-east-2.amazonaws.com/urbaniqa/payments:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:701179923456:repository/urbaniqa/payments",
]

container_port         = 8080
health_check_path      = "/healthz"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 180

host_headers = ["payments-qa.urbani.io"]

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
# For an app that fetches its own configuration from Secrets Manager at boot.
# Every secret under a listed prefix is readable by the task role, including
# groups created later. Keep it narrow; omit it entirely for an app that takes
# its secrets through container_secrets instead.
#
# readable_secret_prefixes = ["qa/UrbaniApp/"]

container_secrets = {
  # DB
  PGDATABASE = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGDATABASE::"
  PGHOST     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGHOST::"
  PGPASSWORD = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGPASSWORD::"
  PGPORT     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGPORT::"
  PGRDHOST   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGRDHOST::"
  PGUSER     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGUSER::"

  # Follower
  FOLLOWER_DB_HOST     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:FOLLOWER_DB_HOST::"
  FOLLOWER_DB_DATABASE = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:FOLLOWER_DB_DATABASE::"
  FOLLOWER_DB_USER     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGUSER::"
  FOLLOWER_DB_PASSWORD = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGPASSWORD::"
  FOLLOWER_DB_PORT     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:FOLLOWER_DB_PORT::"

  # StaticDB
  STATIC_DB_DATABASE = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc:STATIC_DB_DATABASE::"
  STATIC_DB_HOST     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc:STATIC_DB_HOST::"
  STATIC_DB_PASSWORD = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc:STATIC_DB_PASSWORD::"
  STATIC_DB_PORT     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc:STATIC_DB_PORT::"
  STATIC_DB_USER     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc:STATIC_DB_USER::"

  # Redis: provided by the platform via enable_cache_access = true, which injects
  # REDIS_ENDPOINT, REDIS_PORT, REDIS_USER and REDIS_TLS for the in-VPC Valkey
  # cluster (urbaniqa-qa-valkey) using ElastiCache IAM auth over TLS. The external
  # redis.io secret (qa/UrbaniApp/Redis) was a temporary cross-account fix and has
  # been deleted. Do NOT declare REDIS_* here: REDIS_PORT would collide with the
  # injected env var, and the external host/password no longer exist. The app
  # image is being updated to read REDIS_ENDPOINT + IAM auth.

  # Misc
  NODE_ENV                  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniPaymenta/Misc-QHcU13:NODE_ENV::"
  AUTH_EXPIRES              = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:AUTH_EXPIRES::"
  AUTH_SECRET               = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:AUTH_SECRET::"
  LOG_LEVEL                 = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:LOG_LEVEL::"
  NODE_ENV                  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:NODE_ENV::"
  PORT                      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:PORT::"
  SENTRY_DSN                = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:SENTRY_DSN::"
  SENTRY_TRACES_SAMPLE_RATE = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:SENTRY_TRACES_SAMPLE_RATE::"
  TZ                        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:TZ::"

  # Twilio
  TWILIO_ACCOUNT_SID = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1:TWILIO_ACCOUNT_SID::"
  TWILIO_AUTH_TOKEN  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1:TWILIO_AUTH_TOKEN::"
  TWILIO_PHONE       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1:TWILIO_PHONE::"
  TWILIO_PHONE1      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1:TWILIO_PHONE1::"
  TWILIO_PHONE2      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1:TWILIO_PHONE2::"
  TWILIO_PHONE3      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1:TWILIO_PHONE3::"

  # Labs
  LABS_PASSWORD = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1:LABS_PASSWORD::"
  LABS_URL      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1:LABS_URL::"
  LABS_USER     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1:LABS_USER::"

  # Firebase
  FIREBASE_KEYS            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Firebase-FbdLwW:FIREBASE_KEYS::"
  FIREBASE_SERVICE_ACCOUNT = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Firebase-FbdLwW:FIREBASE_SERVICE_ACCOUNT::"

  # Payments
  CONEKTA_KEY            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:CONEKTA_KEY::"
  MERCHANTID             = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:MERCHANTID::"
  OPENPAY_PRODUCTION     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:OPENPAY_PRODUCTION::"
  PASSWORD_ECART         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:PASSWORD_ECART::"
  PRIVATE_KEY            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:PRIVATE_KEY::"
  URL_ECART              = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:URL_ECART::"
  USER_ECART             = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:USER_ECART::"
  CASH_PAYMENTS_OXXO     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:CASH_PAYMENTS_OXXO::"
  CASH_PAYMENTS_OXXO_CMP = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6:CASH_PAYMENTS_OXXO_CMP::"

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

  # Flags
  CAMP_RA        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:CAMP_RA::"
  CAMP_RM        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:CAMP_RM::"
  CF_EMAIL       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:CF_EMAIL::"
  CF_KEY         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:CF_KEY::"
  CH_STATUS_PROV = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:CH_STATUS_PROV::"
  TICKETDISCOUNT = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:TICKETDISCOUNT::"
  TRAOFFLINE     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:TRAOFFLINE::"

  # Wallet
  NEW_WALLET_SERVICE_URL               = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:NEW_WALLET_SERVICE_URL::"
  URBICOINS_MAX                        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:URBICOINS_MAX::"
  WALLET_REWARD_RECONCILIATION_ENABLED = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:WALLET_REWARD_RECONCILIATION_ENABLED::"
  WALLET_SERVICE_KEY                   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:WALLET_SERVICE_KEY::"
}

# The execution role may resolve exactly these ten secrets and nothing else.
extra_readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Firebase-FbdLwW",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Crypto-vnSAlP",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniPaymenta/Misc-QHcU13"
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
# creating one. `make app-output APP=payments` then prints the workflow to
# commit. Create a GitHub environment named "qa" with required reviewers; that
# is the manual gate, and the role trusts only jobs running inside it.
#
# github_repository = "payments"

# --- Application configuration --------------------------------------------
#
# src/config/configEnv.js resolves each runtime secret through an env var with a
# dev/ default, so an unset variable sends a QA task at another environment's
# secret. Granting qa/UrbaniApp/* above is not enough on its own — the names
# have to be redirected too.
#
# Only the two that have a QA group are set. The other four defaults point at
# secrets that do not exist in this account at all, under any prefix:
#
#   SECRET_GUIDELINES_NAME            dev/UrbaniApp/Guidelines
#   SECRET_EMAIL_NAME                 dev/UrbaniApp/Email
#   SECRET_AMOUNTS_NAME               dev/UrbaniApp/Amounts
#   SECRET_VERIFF_CREDENTIALS_NAME    prod/veriff-credentials/creds
#   SECRET_FIREBASE_CREDENTIALS_NAME  proyecto-ruta-f8800
#
# Create the QA groups and add the names here, or expect those code paths to
# fail at the point they are first exercised rather than at boot.

container_environment = {
  SECRET_TWILIO_NAME = "qa/UrbaniApp/Twilio"
  SECRET_WALLET_NAME = "qa/UrbaniApp/Wallet"
  REDIS_HOST         = "master.urbaniqa-qa-valkey.eaw2ez.use1.cache.amazonaws.com"

  # Inside the VPC through Service Connect. The public
  # https://recharges-qa.urbani.io, still in qa/UrbaniApp/Integrations, went
  # out through the NAT gateway and Cloudflare refused it with a 403.
  URBANI_RECARGAS_BASE_URL = "https://recharges-qa.urbani.io"
}

tags = {
  owner = "payments-team"
}
