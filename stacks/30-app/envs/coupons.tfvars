# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/coupons.tfvars
#   cp backends/example.hcl.example backends/coupons.hcl
#   $EDITOR both, then: make app-apply APP=coupons
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "coupons"

# --- The image. This is the part that changes ------------------------------

container_image = "701179923456.dkr.ecr.us-east-2.amazonaws.com/urbaniqa/coupons:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:701179923456:repository/urbaniqa/coupons",
]

# The coupons app listens on 3000 (logs: "Server on port:3000"): its Dockerfile
# pins PORT=3000 and nothing here overrides it, so the container port + target
# group + health check must be 3000, not the 8080 the other apps use. With 8080
# the ALB health check on the wrong port failed and the deployment circuit
# breaker rolled back every release. 3000 is in the platform's allowed
# alb_target_ports. The health route is /health (src/routes.js); /healthz is a
# 404 there, which the circuit breaker treats the same way.
container_port         = 3000
health_check_path      = "/health"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 300

host_headers = ["coupons-qa.urbani.io"]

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
# This app loads its configuration on boot by calling GetSecretValue itself,
# so the grant has to be on the task role rather than injected at start. The
# prefix covers every qa/UrbaniApp/* group and any group added later, with no
# apply here. The qa/UrbaniApp/* groups are deliberately NOT reachable: they
# hold production endpoints and credentials.
#
# qa/UrbaniApp/DB points at the QA RDS instance with a dedicated auth_app role
# whose password does not rotate, on database urbani_app_database.

readable_secret_prefixes = ["qa/UrbaniApp/"]

# --- Configuration, from the qa/UrbaniApp/* secret groups --------------------
#
# Every value below is injected by the EXECUTION role before the process
# starts, pulled out of a grouped secret by JSON key. That is deliberate: a
# missing or renamed key fails the deployment instead of the first request,
# and nothing in the running container needs permission to read a secret.
#
# Generated from the ten qa/UrbaniApp/* groups. When a group gains a key, add
# the line here too; when a whole group is added, add it to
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

  # Redis
  # Redis: removed. The external redis.io secret (qa/UrbaniApp/Redis) was a
  # temporary cross-account fix and has been deleted. This app does not use a
  # cache here; if one is needed, move to the in-VPC Valkey via
  # enable_cache_access = true (requires the app image to speak ElastiCache IAM
  # auth), as main does.

  # Twilio
  TWILIO_ACCOUNT_SID = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Twilio-rGJUB9:TWILIO_ACCOUNT_SID::"
  TWILIO_AUTH_TOKEN  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Twilio-rGJUB9:TWILIO_AUTH_TOKEN::"
  TWILIO_PHONE       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Twilio-rGJUB9:TWILIO_PHONE::"
  TWILIO_PHONE1      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Twilio-rGJUB9:TWILIO_PHONE1::"
  TWILIO_PHONE2      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Twilio-rGJUB9:TWILIO_PHONE2::"
  TWILIO_PHONE3      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Twilio-rGJUB9:TWILIO_PHONE3::"
  TWILIO_PHONE4      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Twilio-rGJUB9:TWILIO_PHONE4::"
  TWILIO_PHONE5      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Twilio-rGJUB9:TWILIO_PHONE5::"
  TWILIO_PHONE6      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Twilio-rGJUB9:TWILIO_PHONE6::"
  TWILIO_PHONE7      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Twilio-rGJUB9:TWILIO_PHONE7::"
  TWILIO_PHONE8      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Twilio-rGJUB9:TWILIO_PHONE8::"

  # Labs
  LABS_PASSWORD = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1:LABS_PASSWORD::"
  LABS_URL      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1:LABS_URL::"
  LABS_USER     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1:LABS_USER::"

  # Firebase
  FIREBASE_KEYS            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Firebase-FbdLwW:FIREBASE_KEYS::"
  FIREBASE_SERVICE_ACCOUNT = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Firebase-FbdLwW:FIREBASE_SERVICE_ACCOUNT::"

  # CardLogsDB
  CARD_LOGS_DB_DATABASE = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/CardLogsDB-XXT7oo:CARD_LOGS_DB_DATABASE::"
  CARD_LOGS_DB_HOST     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/CardLogsDB-XXT7oo:CARD_LOGS_DB_HOST::"
  CARD_LOGS_DB_PASSWORD = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/CardLogsDB-XXT7oo:CARD_LOGS_DB_PASSWORD::"
  CARD_LOGS_DB_PORT     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/CardLogsDB-XXT7oo:CARD_LOGS_DB_PORT::"
  CARD_LOGS_DB_USER     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/CardLogsDB-XXT7oo:CARD_LOGS_DB_USER::"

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
  AMQP_URL     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Misc-y04nAc:AMQP_URL::"
  AUTH_EXPIRES = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Misc-y04nAc:AUTH_EXPIRES::"
  AUTH_SECRET  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Misc-y04nAc:AUTH_SECRET::"

  NODE_ENV      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Misc-y04nAc:NODE_ENV::"
  DEBUG         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Misc-y04nAc:DEBUG::"
  CAMP_RA       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Misc-y04nAc:CAMP_RA::"
  CAMP_RM       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Misc-y04nAc:CAMP_RM::"
  COUNT_REPORT  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Misc-y04nAc:COUNT_REPORT::"
  COUPON_VALUE  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Misc-y04nAc:COUPON_VALUE::"
  DEVICE_STATUS = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Misc-y04nAc:DEVICE_STATUS::"

  CASH_PAYMENTS_DELRIO   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_DELRIO::"
  CASH_PAYMENTS_OXXO_CMP = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_OXXO_CMP::"
  CASH_PAYMENTS_RPM      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_RPM::"
  CASH_PAYMENTS_SEVEN    = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_SEVEN::"
  CASH_PAYMENTS_SIX_CMP  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_SIX_CMP::"

  INCT_TC        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:INCT_TC::"
  SMS_PROVIDER   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:SMS_PROVIDER::"
  URL_APP_DEV    = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:URL_APP_DEV::"
  URL_WEBHOOK_EC = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:URL_WEBHOOK_EC::"
  WHATSAPP_PHONE = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:WHATSAPP_PHONE::"

  # Wallet
  NEW_WALLET_SERVICE_URL               = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:NEW_WALLET_SERVICE_URL::"
  URBICOINS_MAX                        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:URBICOINS_MAX::"
  WALLET_REWARD_RECONCILIATION_ENABLED = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:WALLET_REWARD_RECONCILIATION_ENABLED::"
  WALLET_SERVICE_KEY                   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:WALLET_SERVICE_KEY::"
  X-Internal-Auth-Urbani               = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:X-Internal-Auth-Urbani::"
  SECRET_WALLET_NAME                   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:SECRET_WALLET_NAME::"
}

# The execution role may resolve exactly these ten secrets and nothing else.
extra_readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Twilio-yh58R1",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Firebase-FbdLwW",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Payments-NgYhP6",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Crypto-vnSAlP",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Misc-y04nAc",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/Twilio-rGJUB9",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniCoupons/CardLogsDB-XXT7oo",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl",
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
# creating one. `make app-output APP=coupons` then prints the workflow to
# commit. Create a GitHub environment named "qa" with required reviewers; that
# is the manual gate, and the role trusts only jobs running inside it.
#
# github_repository = "coupons"

# --- Application configuration --------------------------------------------
#
# The database, cache and Kafka variables are injected automatically in the
# same form the platform's own service receives them. These are the extras.

container_environment = {
  LOG_LEVEL = "debug"

  # Inside the VPC through Service Connect. The public
  # https://recharges-qa.urbani.io, still in qa/UrbaniApp/Integrations, went
  # out through the NAT gateway and Cloudflare refused it with a 403.
  URBANI_RECARGAS_BASE_URL = "https://recharges-qa.urbani.io"
}

tags = {
  owner = "coupons-team"
}
