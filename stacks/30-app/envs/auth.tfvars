# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/auth.tfvars
#   cp backends/example.hcl.example backends/auth.hcl
#   $EDITOR both, then: make app-apply APP=auth
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "auth"

# --- The image. This is the part that changes ------------------------------

container_image = "562974826616.dkr.ecr.us-east-2.amazonaws.com/urbani-prod/auth:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:562974826616:repository/urbani-prod/auth",
]

container_port         = 8080
health_check_path      = "/healthz"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 100

host_headers = ["auth-prod.urbani.io"]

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

cpu_architecture = "ARM64" # urbaniprod/auth:latest is a multi-arch image (amd64 + arm64); Graviton runs the arm64 half

# --- What it may reach -----------------------------------------------------
#
# Every line here is a security group rule and a credential grant. An app that
# names nothing reaches nothing, which is the right starting point.

# database_access requires the workload to expose standalone RDS instances.
# Aurora is used instead; the app connects via Secrets Manager (PGHOST etc.).
database_access     = []
enable_cache_access = false # platform cache not deployed; Redis comes from Secrets Manager
enable_kafka_access = false

# --- Secrets -----------------------------------------------------------------
#
# This app loads its configuration on boot by calling GetSecretValue itself,
# so the grant has to be on the task role rather than injected at start. The
# prefix covers every prod/UrbaniApp/* group and any group added later, with no
# apply here. The prod/UrbaniApp/* groups are deliberately NOT reachable: they
# hold production endpoints and credentials.
#
# prod/UrbaniApp/DB points at the prod RDS instance with a dedicated auth_app role
# whose password does not rotate, on database urbani_app_database.

readable_secret_prefixes = ["prod/UrbaniApp/"]

# --- Configuration, from the prod/UrbaniApp/* secret groups --------------------
#
# Every value below is injected by the EXECUTION role before the process
# starts, pulled out of a grouped secret by JSON key. That is deliberate: a
# missing or renamed key fails the deployment instead of the first request,
# and nothing in the running container needs permission to read a secret.
#
# Generated from the ten prod/UrbaniApp/* groups. When a group gains a key, add
# the line here too; when a whole group is added, add it to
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
  SECRET_WALLET_NAME        = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:SECRET_WALLET_NAME::"
  SESSION_COUNT             = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:SESSION_COUNT::"
  TICKETDISCOUNT            = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:TICKETDISCOUNT::"
  TRAOFFLINE                = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:TRAOFFLINE::"
  LEDGER_ORIGIN             = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:LEDGER_ORIGIN::"
  
  # SENTRY_DSN                = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:SENTRY_DSN::"
  # SENTRY_TRACES_SAMPLE_RATE = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:SENTRY_TRACES_SAMPLE_RATE::"
  
  # Config - prod/FinanceTransaction/Config

  # API_KEY             = "/UrbaniAppFinancial/Security-:API_KEY::"
  # CRYPTO_KEY          = "/UrbaniAppFinancial/Security-:CRYPTO_KEY::"

  # FINANCE_TRANSACTION_API_KEY     = "/Financial/Transaction-:API_KEY::"
  # FINANCE_TRANSACTION_CRYPTO_KEY  = "/Financial/Transaction-:CRYPTO_KEY::"
  # FINANCE_TRANSACTION_BASE_URL    = "/FinanceTransaction/Config-:FINANCE_TRANSACTION_BASE_URL::"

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

  # Firebase
  FIREBASE_KEYS            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Firebase-FbdLwW:FIREBASE_KEYS::"
  FIREBASE_SERVICE_ACCOUNT = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Firebase-FbdLwW:FIREBASE_SERVICE_ACCOUNT::"

  # Payments
  CONEKTA_KEY        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Payments-NgYhP6:CONEKTA_KEY::"
  MERCHANTID         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Payments-NgYhP6:MERCHANTID::"
  OPENPAY_PRODUCTION = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Payments-NgYhP6:OPENPAY_PRODUCTION::"
  PASSWORD_ECART     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Payments-NgYhP6:PASSWORD_ECART::"
  PRIVATE_KEY        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Payments-NgYhP6:PRIVATE_KEY::"
  URL_ECART          = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Payments-NgYhP6:URL_ECART::"
  USER_ECART         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Payments-NgYhP6:USER_ECART::"

  # Crypto
  AES_IV  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Crypto-vnSAlP:AES_IV::"
  AES_KEY = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Crypto-vnSAlP:AES_KEY::"

  # Integrations
  AMQP_URL               = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:AMQP_URL::"
  CASH_PAYMENTS_DELRIO   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_DELRIO::"
  CASH_PAYMENTS_OXXO_CMP = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_OXXO_CMP::"
  CASH_PAYMENTS_RPM      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_RPM::"
  CASH_PAYMENTS_SEVEN    = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_SEVEN::"
  CASH_PAYMENTS_SIX_CMP  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:CASH_PAYMENTS_SIX_CMP::"
  INCT_TC                = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:INCT_TC::"
  LABS_PASSWORD          = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:LABS_PASSWORD::"
  LABS_URL               = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:LABS_URL::"
  LABS_USER              = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:LABS_USER::"
  SMS_PROVIDER           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:SMS_PROVIDER::"
  URL_APP_DEV            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:URL_APP_DEV::"
  URL_WEBHOOK_EC         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:URL_WEBHOOK_EC::"
  WHATSAPP_PHONE         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC:WHATSAPP_PHONE::"

  # Flags
  CAMP_RA        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Flags-BUAFHQ:CAMP_RA::"
  CAMP_RM        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Flags-BUAFHQ:CAMP_RM::"
  CF_EMAIL       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Flags-BUAFHQ:CF_EMAIL::"
  CF_KEY         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Flags-BUAFHQ:CF_KEY::"
  CH_STATUS_PROV = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Flags-BUAFHQ:CH_STATUS_PROV::"
  TICKETDISCOUNT = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Flags-BUAFHQ:TICKETDISCOUNT::"
  TRAOFFLINE     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Flags-BUAFHQ:TRAOFFLINE::"

  GUARDSQUARE_NPM_TOKEN           = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-CpdWCM:GUARDSQUARE_NPM_TOKEN::"

  GUARDSQUARE_PUBLIC_KEY_ANDROID  = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-CpdWCM:GUARDSQUARE_PUBLIC_KEY_ANDROID::"
  GUARDSQUARE_PRIVATE_KEY_ANDROID = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-CpdWCM:GUARDSQUARE_PRIVATE_KEY_ANDROID::"  

  GUARDSQUARE_PUBLIC_KEY_IOS       = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-ios-JmyGl8:GUARDSQUARE_PUBLIC_KEY_IOS::"
  GUARDSQUARE_PRIVATE_KEY_IOS      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-ios-JmyGl8:GUARDSQUARE_PRIVATE_KEY_IOS::"
}

# The execution role may resolve exactly these ten secrets and nothing else.
extra_readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/DB-mE6JZS",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/StaticDB-zrMMDc",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Misc-q6ETma",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Twilio-yh58R1",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Firebase-FbdLwW",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Payments-NgYhP6",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Crypto-vnSAlP",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Integrations-I5VOtC",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:prod/UrbaniApp/Flags-BUAFHQ",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-CpdWCM",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-ios-JmyGl8"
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
# The repository that builds this image, name only; the organization is set
# once on the platform. A workflow there assumes <name>-deploy through OIDC —
# no access key anywhere, which is also the only option: the workload SCP
# denies creating one. `make app-output APP=auth` prints the workflow.
#
# Create a GitHub environment called "prod" in the repository and give it
# required reviewers; that is the manual gate. The role trusts only jobs that
# run inside it.
#
# github_repository = "auth"   # images are built by CodePipeline here, not GitHub Actions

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
#
# The database, cache and Kafka variables are injected automatically in the
# same form the platform's own service receives them. These are the extras.

container_environment = {
  # REDIS_HOST supplied by container_secrets from prod/urbaniApp/Misc.
  # REDIS_IAM_AUTH and REDIS_IAM_CACHE_NAME removed: no platform Valkey in prod.
  SECRET_TWILIO_NAME   = "prod/urbaniApp/Twilio"

  # Sender for SES. Stays on urbani.io: it is the only domain verified here,
  # and sender identity needs a verified domain (DKIM in DNS). We have no DNS
  # access to urbani.com.mx, so it cannot be a sender. Teammates at
  # urbani.com.mx are RECIPIENTS, verified per-address (no DNS) — see
  # stacks/25-ses. The app must put no-reply@urbani.io in From and the
  # teammate address in To, never the other way round.
  AWS_SES_FROM_EMAIL = "no-reply@urbani.io"

  # Inside the VPC through Service Connect. The public
  # https://recharges-prod.urbani.io, still in prod/UrbaniApp/Integrations, went
  # out through the NAT gateway and Cloudflare refused it with a 403.
  URBANI_RECARGAS_BASE_URL = "http://recharges"
}

# Lets the task role send through the SES identity. The ARN is the send_policy_arn
# output of stacks/25-ses (deterministic name: urbaniprod-prod-ses-send).
extra_task_policy_arns = {
  ses = "arn:aws:iam::701179923456:policy/urbaniprod-prod-ses-send"
}

tags = {
  owner = "auth-team"
}
