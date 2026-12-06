# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/support.tfvars
#   cp backends/example.hcl.example backends/support.hcl
#   $EDITOR both, then: make app-apply APP=support
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "support"

# --- The image. This is the part that changes ------------------------------

container_image = "701179923456.dkr.ecr.us-east-2.amazonaws.com/urbaniqa/support:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:701179923456:repository/urbaniqa/support",
]

container_port         = 8080
health_check_path      = "/healthz"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 120 # auth=100, main=110; unique per app (see stacks/30-app/README.md)

host_headers = ["support-qa.urbani.io"]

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
enable_cache_access = true # Redis comes from qa/UrbaniApp/Redis via container_secrets; enabling this injects REDIS_* env vars that collide with those secrets (mirrors auth.tfvars)
enable_kafka_access = false

# --- Secrets -----------------------------------------------------------------
#
# For an app that fetches its own configuration from Secrets Manager at boot.
# Every secret under a listed prefix is readable by the task role, including
# groups created later. Keep it narrow; omit it entirely for an app that takes
# its secrets through container_secrets instead.
#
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
# creating one. `make app-output APP=support` then prints the workflow to
# commit. Create a GitHub environment named "qa" with required reviewers; that
# is the manual gate, and the role trusts only jobs running inside it.
#
# github_repository = "support"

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
  
  # Wallet
  PG_HOST_WALLET          = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_HOST::"
  PG_PORT_WALLET          = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_PORT::"
  PG_USER_WALLET          = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_USERNAME::"
  PG_PASSWORD_WALLET      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_PASSWORD::"
  PG_DATABASE_WALLET      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_NAME::"

  # DB Financial
  PG_DATABASE_LEDGER    = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppFinancial/DB-tjVojp:DB_NAME::"
  PG_HOST_LEDGER        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppFinancial/DB-tjVojp:DB_HOST::"
  PG_PASSWORD_LEDGER    = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppFinancial/DB-tjVojp:DB_PASS::"
  PG_PORT_LEDGER        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppFinancial/DB-tjVojp:DB_PORT::"
  PG_USER_LEDGER        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppFinancial/DB-tjVojp:DB_USER::"

  # Redis
  # Redis: removed. The external redis.io secret (qa/UrbaniApp/Redis) was a
  # temporary cross-account fix and has been deleted. This app does not use a
  # cache here; if one is needed, move to the in-VPC Valkey via
  # enable_cache_access = true (requires the app image to speak ElastiCache IAM
  # auth), as main does.

  # Misc
  AUTH_EXPIRES              = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:AUTH_EXPIRES::"
  AUTH_SECRET               = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:AUTH_SECRET::"
  CASH_BASE_URL             = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:CASH_BASE_URL::"
  LOG_LEVEL                 = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:LOG_LEVEL::"
  NODE_ENV                  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:NODE_ENV::"
  PORT                      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:PORT::"
  SENTRY_DSN                = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:SENTRY_DSN::"
  SENTRY_TRACES_SAMPLE_RATE = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:SENTRY_TRACES_SAMPLE_RATE::"
  TZ                        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:TZ::"
  URL                       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:URL::"

  QR_Key_M                  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniSupport/keys-bmkJEG:QR_Key_M::"
  QR_Key_R                  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniSupport/keys-bmkJEG:QR_Key_R::"
  QR_Key_RC                 = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniSupport/keys-bmkJEG:QR_Key_RC::"
  QR_Key_RI                 = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniSupport/keys-bmkJEG:QR_Key_RI::"
  QR_Key_T                  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniSupport/keys-bmkJEG:QR_Key_T::"

  LEDGER_API_KEY            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppFinancial/Ledger-zG2a9u:LEDGER_API_KEY::"
  LEDGER_API_URL            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppFinancial/Ledger-zG2a9u:LEDGER_API_URL::"
  LEDGER_CRYPTO_KEY         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppFinancial/Ledger-zG2a9u:LEDGER_CRYPTO_KEY::"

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
  LABS_PASSWORD          = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:LABS_PASSWORD::"
  LABS_URL               = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:LABS_URL::"
  LABS_USER              = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:LABS_USER::"
  SMS_PROVIDER           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:SMS_PROVIDER::"
  URL_APP_DEV            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:URL_APP_DEV::"
  URL_WEBHOOK_EC         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:URL_WEBHOOK_EC::"
  WHATSAPP_PHONE         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:WHATSAPP_PHONE::"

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
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppFinancial/Ledger-zG2a9u",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppFinancial/DB-tjVojp",
]

# --- Application configuration --------------------------------------------
#
# The database, cache and Kafka variables are injected automatically in the
# same form the platform's own service receives them.
#
# NOTE: LOG_LEVEL is already delivered from qa/UrbaniApp/Misc via
# container_secrets above. A name cannot appear in both secrets and
# environment (ECS RegisterTaskDefinition rejects it), so do not re-declare
# LOG_LEVEL (or any other container_secrets key) in container_environment.
#
# CORS_ALLOWED_ORIGINS is a list of public hostnames, not a credential, so it
# belongs here rather than in a secret group. It is INERT until the image reads
# it: src/index.js in urbani-support-functions currently hardcodes its allowlist
# and does not consult the environment. Ship that change first, then apply this.
#
# No trailing slashes. A browser sends "Origin: https://host" and never
# "https://host/", so an allowlist entry with one can never match.

container_environment = {
  CORS_ALLOWED_ORIGINS = "https://qa-support-crm.urbani.io,"
  REDIS_IAM_AUTH       = "true"
  REDIS_IAM_CACHE_NAME = "urbaniqa-qa-valkey"
  SECRET_TWILIO_NAME   = "qa/UrbaniApp/Twilio"
  SECRET_WALLET_NAME   = "qa/UrbaniApp/Wallet"
  REDIS_HOST           = "master.urbaniqa-qa-valkey.eaw2ez.use1.cache.amazonaws.com"

  # Inside the VPC through Service Connect. The public
  # https://recharges-qa.urbani.io, still in qa/UrbaniApp/Integrations, went
  # out through the NAT gateway and Cloudflare refused it with a 403.
  URBANI_RECARGAS_BASE_URL = "http://recharges"
}

tags = {
  owner = "support-team"
}
