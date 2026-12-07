# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/info.tfvars
#   cp backends/example.hcl.example backends/info.hcl
#   $EDITOR both, then: make app-apply APP=info
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "info"

# --- The image. This is the part that changes ------------------------------

container_image = "562974826616.dkr.ecr.us-east-2.amazonaws.com/urbani-prod/info:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:562974826616:repository/urbani-prod/info",
]

container_port         = 8080
health_check_path      = "/healthz"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 130 # auth=100, main=110, support=120; see stacks/30-app/README.md

host_headers = ["info-prod.urbani.io"]

# --- Sizing ----------------------------------------------------------------
#
# One task, on Fargate Spot at roughly 70% off on-demand. What a reclaim costs
# Prod is a minute or two of 503 for this app while ECS places a replacement;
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

database_access     = []
enable_cache_access = false # Redis comes from prod/UrbaniApp/Redis; the platform Valkey needs IAM auth this app does not speak
enable_kafka_access = false

# --- Secrets -----------------------------------------------------------------
#
# For an app that fetches its own configuration from Secrets Manager at boot.
# Every secret under a listed prefix is readable by the task role, including
# groups created later. Keep it narrow; omit it entirely for an app that takes
# its secrets through container_secrets instead.
#
# info also fetches some secrets itself at RUNTIME with its TASK role (e.g.
# SECRET_WALLET_NAME = prod/UrbaniApp/Wallet below), so the task role needs
# GetSecretValue on that prefix — without it the app fails with
# "not authorized to perform: secretsmanager:GetSecretValue on prod/UrbaniApp/Wallet".
readable_secret_prefixes = ["prod/UrbaniApp/"]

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
# stacks/20-workload/envs/prod.tfvars, apply the platform, and uncomment below.
# The app gets a <name>-deploy role a workflow assumes through OIDC — no access
# key anywhere, which is also the only option, since the workload SCP denies
# creating one. `make app-output APP=info` then prints the workflow to
# commit. Create a GitHub environment named "prod" with required reviewers; that
# is the manual gate, and the role trusts only jobs running inside it.
#
# github_repository = "info"

# --- Secrets -----------------------------------------------------------------
#
# main is built from urbani_app_node, the same codebase family as auth, and
# reads its configuration from the prod/UrbaniApp/* Secrets Manager groups on
# boot. The execution role resolves each value by JSON key before the process
# starts, so a missing/renamed key fails the deployment rather than the first
# request. The prod/UrbaniApp/* groups are deliberately NOT reachable — they
# hold non-prod endpoints and credentials.
#
# This mirrors stacks/30-app/envs/auth.tfvars. When a group gains a key, add
# the line here; when a whole group is added, add it to
# extra_readable_secret_arns as well.

container_secrets = {
  # DB
  PGDATABASE = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DB-xxUFtk:PGDATABASE::"
  PGHOST     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DB-xxUFtk:PGHOST::"
  PGPASSWORD = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DB-xxUFtk:PGPASSWORD::"
  PGPORT     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DB-xxUFtk:PGPORT::"
  PGRDHOST   = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DB-xxUFtk:PGRDHOST::"
  PGUSER     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DB-xxUFtk:PGUSER::"

  # Follower
  FOLLOWER_DB_HOST     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/FollowerDB-x8VjRo:FOLLOWER_DB_HOST::"
  FOLLOWER_DB_DATABASE = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/FollowerDB-x8VjRo:FOLLOWER_DB_DATABASE::"
  FOLLOWER_DB_USER     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/FollowerDB-x8VjRo:FOLLOWER_DB_USER::"
  FOLLOWER_DB_PASSWORD = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/FollowerDB-x8VjRo:FOLLOWER_DB_PASSWORD::"
  FOLLOWER_DB_PORT     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/FollowerDB-x8VjRo:FOLLOWER_DB_PORT::"

  # StaticDB
  STATIC_DB_DATABASE = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DBStatic-5HJKek:STATIC_DB_DATABASE::"
  STATIC_DB_HOST     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DBStatic-5HJKek:STATIC_DB_HOST::"
  STATIC_DB_PASSWORD = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DBStatic-5HJKek:STATIC_DB_PASSWORD::"
  STATIC_DB_PORT     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DBStatic-5HJKek:STATIC_DB_PORT::"
  STATIC_DB_USER     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DBStatic-5HJKek:STATIC_DB_USER::"

  # Redis
  # Redis: removed. The external redis.io secret (prod/UrbaniApp/Redis) was a
  # temporary cross-account fix and has been deleted. This app does not use a
  # cache here; if one is needed, move to the in-VPC Valkey via
  # enable_cache_access = true (requires the app image to speak ElastiCache IAM
  # auth), as main does.

  # Misc
  DEBUG                     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:DEBUG::"
  TZ                        = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:TZ::"
  URBICOINS_MAX             = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:URBICOINS_MAX::"
  URL_FB                    = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:URL_FB::"
  WHATSAPP_ATTEMPS          = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:WHATSAPP_ATTEMPS::"
  WHATSAPP_PHONE            = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:WHATSAPP_PHONE::"
  COUNT_REPORT              = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:COUNT_REPORT::"
  DAYSGPS                   = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:DAYSGPS::"
  DEVICE_STATUS             = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:DEVICE_STATUS::"
  FINISH_PROMO              = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:FINISH_PROMO::"
  INEGI_BALANCE             = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:INEGI_BALANCE::"
  INEGI_LIMIT_BALANCE       = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:INEGI_LIMIT_BALANCE::"
  INTEGRITY_QR_REQUIRE_UNEXPIRED = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:INTEGRITY_QR_REQUIRE_UNEXPIRED::"
  LIMIT_TW                  = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:LIMIT_TW::"
  MAX_BALANCE               = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:MAX_BALANCE::"
  NODE_ENV                  = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:NODE_ENV::"
  PIN_ATTEMPTS              = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:PIN_ATTEMPTS::"
  PROCESS_ACCESS            = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:PROCESS_ACCESS::"
  PROJECT_TIMEOUT           = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:PROJECT_TIMEOUT::"
  REDIS_HOST                = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:REDIS_HOST::"
  SESSION_COUNT             = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:SESSION_COUNT::"
  TICKETDISCOUNT            = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:TICKETDISCOUNT::"
  TRAOFFLINE                = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:TRAOFFLINE::"
  
  # SENTRY_DSN                = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:SENTRY_DSN::"
  # SENTRY_TRACES_SAMPLE_RATE = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:SENTRY_TRACES_SAMPLE_RATE::"

  # Twilio
  TWILIO_ACCOUNT_SID = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:TWILIO_ACCOUNT_SID::"
  TWILIO_AUTH_TOKEN  = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:TWILIO_AUTH_TOKEN::"
  TWILIO_PHONE       = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:TWILIO_PHONE::"
  TWILIO_PHONE1      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:TWILIO_PHONE1::"
  TWILIO_PHONE2      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:TWILIO_PHONE2::"
  TWILIO_PHONE3      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:TWILIO_PHONE3::"
  TWILIO_PHONE4      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:TWILIO_PHONE4::"
  TWILIO_PHONE5      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:TWILIO_PHONE5::"
  TWILIO_PHONE6      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:TWILIO_PHONE6::"
  TWILIO_PHONE7      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:TWILIO_PHONE7::"
  TWILIO_PHONE8      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:TWILIO_PHONE8::"
  SMS_ATTEMPS        = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:SMS_ATTEMPS::"
  SMS_PROVIDER       = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:SMS_PROVIDER::"
  SPAM_QTY           = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5:SPAM_QTY::"

  # Firebase: create prod/UrbaniApp/Firebase in account 562974826616, then
  # uncomment with the correct ARN.
  FIREBASE_KEYS            = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Firebase-zjsy5G:FIREBASE_KEYS::"
  FIREBASE_SERVICE_ACCOUNT = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/FIREBASE_SERVICE_ACCOUNT-PjVBnr:FIREBASE_SERVICE_ACCOUNT::"

  # Payments
  # CONEKTA_KEY        = "/UrbaniApp/Payments-NgYhP6:CONEKTA_KEY::"
  # PASSWORD_ECART     = "/UrbaniApp/Payments-NgYhP6:PASSWORD_ECART::"
  # PRIVATE_KEY        = "/UrbaniApp/Payments-NgYhP6:PRIVATE_KEY::"
  # URL_ECART          = "/UrbaniApp/Payments-NgYhP6:URL_ECART::"
  # USER_ECART         = "/UrbaniApp/Payments-NgYhP6:USER_ECART::"

  # Crypto
  AES_IV  = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Crypto-av0brU:AES_IV::"
  AES_KEY = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Crypto-av0brU:AES_KEY::"

  AMQP_URL = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:AMQP_URL::"

  # Integrations
  CAMP_RA = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CAMP_RA::"
  CAMP_RM = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CAMP_RM::"
  CASH_PAYMENTS_DELRIO   = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CASH_PAYMENTS_DELRIO::"
  CASH_PAYMENTS_OXXO_CMP = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CASH_PAYMENTS_OXXO_CMP::"
  CASH_PAYMENTS_RPM      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CASH_PAYMENTS_RPM::"
  CASH_PAYMENTS_SEVEN    = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CASH_PAYMENTS_SEVEN::"
  CASH_PAYMENTS_SIX_CMP  = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CASH_PAYMENTS_SIX_CMP::"
  CASH_BASE_URL          = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CASH_BASE_URL::"

  #INCT_TC                = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:INCT_TC::"
  #SMS_PROVIDER           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:SMS_PROVIDER::"
  #URL_APP_DEV            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:URL_APP_DEV::"
  #URL_WEBHOOK_EC         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:URL_WEBHOOK_EC::"
  #WHATSAPP_PHONE         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:WHATSAPP_PHONE::"

  # Flags
  #CAMP_RA        = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-BUAFHQ:CAMP_RA::"
  #CAMP_RM        = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-BUAFHQ:CAMP_RM::"
  #CF_EMAIL       = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-BUAFHQ:CF_EMAIL::"
  #CF_KEY         = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-BUAFHQ:CF_KEY::"
  #CH_STATUS_PROV = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-BUAFHQ:CH_STATUS_PROV::"
  #TICKETDISCOUNT = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-BUAFHQ:TICKETDISCOUNT::"
  #TRAOFFLINE     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-BUAFHQ:TRAOFFLINE::"

  # Wallet
  NEW_WALLET_SERVICE_URL               = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Wallet-UDrVOh:NEW_WALLET_SERVICE_URL::"
  URBICOINS_MAX                        = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Wallet-UDrVOh:URBICOINS_MAX::"
  WALLET_REWARD_RECONCILIATION_ENABLED = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Wallet-UDrVOh:WALLET_REWARD_RECONCILIATION_ENABLED::"
  WALLET_SERVICE_KEY                   = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Wallet-UDrVOh:WALLET_SERVICE_KEY::"
  X-Internal-Auth-Urbani               = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Wallet-UDrVOh:X-Internal-Auth-Urbani::"
  LEDGER_ORIGIN                        = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Wallet-UDrVOh:LEDGER_ORIGIN::"
}

# The execution role may resolve exactly these ten secrets and nothing else.
extra_readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/DB-mE6JZS",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/StaticDB-zrMMDc",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Twilio-yh58R1",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Firebase-FbdLwW",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Payments-NgYhP6",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Crypto-av0brU",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Firebase-zjsy5G",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/FIREBASE_SERVICE_ACCOUNT-PjVBnr",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3"
]

# --- Application configuration --------------------------------------------
#
# Redis: enable_cache_access = true injects REDIS_ENDPOINT, REDIS_PORT,
# REDIS_USER, REDIS_TLS and AWS_REGION, and the auth image (urbani_app_auth,
# hotfix/redis-connection) works from those alone: it enables ElastiCache IAM
# auth when a user arrives without a password and signs the replication group
# id it reads off the endpoint. The two values below are explicit overrides of
# those same decisions, kept here so the image that is already deployed - which
# predates the automatic detection - connects too, and so the intent survives
# a future endpoint format change. Neither is a secret.
container_environment = {
  # REDIS_HOST supplied by container_secrets from prod/urbaniApp/Misc.
  # REDIS_IAM_AUTH and REDIS_IAM_CACHE_NAME removed: no platform Valkey in prod.
  SECRET_TWILIO_NAME   = "prod/urbaniApp/Twilio"
  SECRET_WALLET_NAME   = "prod/urbaniApp/Wallet"

  # Inside the VPC through Service Connect. The public
  # https://recharges-prod.urbani.io, still in prod/UrbaniApp/Integrations, went
  # out through the NAT gateway and Cloudflare refused it with a 403.
  URBANI_RECARGAS_BASE_URL = "http://recharges"
}

tags = {
  owner = "info-team"
}
