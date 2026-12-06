# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/main.tfvars
#   cp backends/example.hcl.example backends/main.hcl
#   $EDITOR both, then: make app-apply APP=main
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "main"

# --- The image. This is the part that changes ------------------------------

container_image = "562974826616.dkr.ecr.us-east-2.amazonaws.com/urbani-prod/main:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:562974826616:repository/urbani-prod/main",
]

container_port         = 8080
health_check_path      = "/healthz"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second. 100 is taken by auth, so this app is 110.

listener_rule_priority = 110

host_headers = ["main-prod.urbani.io"]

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
# cpu_architecture = "X86_64" # the CodePipeline managed build action produces amd64 only

# --- What it may reach -----------------------------------------------------
#
# Every line here is a security group rule and a credential grant. An app that
# names nothing reaches nothing, which is the right starting point. Add
# database_access / enable_cache_access / enable_kafka_access only once this
# app is known to need them.

# database_access requires the workload stack to have the database configured.
# The Aurora cluster exists (urbaniprod-prod-aurora) but stacks/20-workload
# needs enable_databases / database config before the app can reference it.
# database_access = ["primary"]
database_access = []

# false, and it has to be. The platform Valkey requires ElastiCache IAM auth:
# the password is a SigV4 token that expires every 15 minutes and must be
# re-signed. This app calls node-redis createClient() with a static
# REDIS_PASSWORD (src/config/redis.js), which cannot do that.
#
# Turning it on was also silently useless: the module injects REDIS_ENDPOINT,
# and src/config/configEnv.js reads REDIS_HOST with a default of "127.0.0.1".
# Different name, so the app never saw it and dialled its own loopback —
# "connect ECONNREFUSED 127.0.0.1:6379", ten times with backoff.

enable_cache_access = false
enable_kafka_access = false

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
# egress_cidrs = ["10.70.0.0/16"]

# --- Deploying from GitHub Actions ------------------------------------------
#
# The repository that builds this image, name only; the organization is set
# once on the platform. Images here are built by CodePipeline, not GitHub
# Actions, so this stays off.
#
# github_repository = "main"

# --- Secrets -----------------------------------------------------------------
#
# main is built from urbani_app_node, the same codebase family as auth, and
# reads its configuration from the prod/UrbaniApp/* Secrets Manager groups on
# boot. The execution role resolves each value by JSON key before the process
# starts, so a missing/renamed key fails the deployment rather than the first
# request. The prod/UrbaniApp/* groups are deliberately NOT reachable — they
# hold non-QA endpoints and credentials.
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
  FOLLOWER_DB_USER     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/FollowerDB-x8VjRo:PGUSER::"
  FOLLOWER_DB_PASSWORD = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/FollowerDB-x8VjRo:PGPASSWORD::"
  FOLLOWER_DB_PORT     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/FollowerDB-x8VjRo:FOLLOWER_DB_PORT::"

  # StaticDB
  STATIC_DB_DATABASE = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DBStatic-5HJKek:STATIC_DB_DATABASE::"
  STATIC_DB_HOST     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DBStatic-5HJKek:STATIC_DB_HOST::"
  STATIC_DB_PASSWORD = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DBStatic-5HJKek:STATIC_DB_PASSWORD::"
  STATIC_DB_PORT     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DBStatic-5HJKek:STATIC_DB_PORT::"
  STATIC_DB_USER     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DBStatic-5HJKek:STATIC_DB_USER::"

  # Redis: provided by the platform via enable_cache_access = true, which injects
  # REDIS_ENDPOINT, REDIS_PORT, REDIS_USER and REDIS_TLS for the in-VPC Valkey
  # cluster (urbaniqa-qa-valkey) using ElastiCache IAM auth over TLS. The external
  # redis.io secret (prod/UrbaniApp/Redis) was a temporary cross-account fix and has
  # been deleted. Do NOT declare REDIS_* here: REDIS_PORT would collide with the
  # injected env var, and the external host/password no longer exist. The app
  # image is being updated to read REDIS_ENDPOINT + IAM auth.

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
  LOG_LEVEL                 = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3:LOG_LEVEL::"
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

  # Firebase: create prod/UrbaniApp/Firebase in account 562974826616, then
  # uncomment with the correct ARN.
  # FIREBASE_KEYS            = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Firebase-XXXXXX:FIREBASE_KEYS::"
  # FIREBASE_SERVICE_ACCOUNT = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Firebase-XXXXXX:FIREBASE_SERVICE_ACCOUNT::"

  # Payments
  # CONEKTA_KEY        = "/UrbaniApp/Payments-NgYhP6:CONEKTA_KEY::"
  # PASSWORD_ECART     = "/UrbaniApp/Payments-NgYhP6:PASSWORD_ECART::"
  # PRIVATE_KEY        = "/UrbaniApp/Payments-NgYhP6:PRIVATE_KEY::"
  # URL_ECART          = "/UrbaniApp/Payments-NgYhP6:URL_ECART::"
  # USER_ECART         = "/UrbaniApp/Payments-NgYhP6:USER_ECART::"

  # Crypto
  AES_IV            = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Crypto-av0brU:AES_IV::"
  AES_KEY           = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Crypto-av0brU:AES_KEY::"
  AUTH_EXPIRES      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Crypto-av0brU:AUTH_EXPIRES::"
  AUTH_SECRET       = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Crypto-av0brU:AUTH_SECRET::"

  # API_KEY     = "/Financial/Transaction-:API_KEY::"
  # CRYPTO_KEY  = "/Financial/Transaction-:CRYPTO_KEY::"

  # AMQP_URL               = ":AMQP_URL::"

  # Integrations
  
  CAMP_RA = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CAMP_RA::"
  CAMP_RM = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CAMP_RM::"
  CASH_PAYMENTS_DELRIO   = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CASH_PAYMENTS_DELRIO::"
  CASH_PAYMENTS_OXXO_CMP = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CASH_PAYMENTS_OXXO_CMP::"
  CASH_PAYMENTS_RPM      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CASH_PAYMENTS_RPM::"
  CASH_PAYMENTS_SEVEN    = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CASH_PAYMENTS_SEVEN::"
  CASH_PAYMENTS_SIX_CMP  = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CASH_PAYMENTS_SIX_CMP::"
  CASH_BASE_URL          = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1:CASH_BASE_URL::"
  
  # Integrations: create prod/UrbaniApp/Integrations in 562974826616 if needed.
  # INCT_TC                = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Integrations-XXXXXX:INCT_TC::"
  # URL_WEBHOOK_EC         = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Integrations-XXXXXX:URL_WEBHOOK_EC::"

  # Flags: create prod/UrbaniApp/Flags in 562974826616 if needed.
  # CF_EMAIL       = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-XXXXXX:CF_EMAIL::"
  # CF_KEY         = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-XXXXXX:CF_KEY::"
  # CH_STATUS_PROV = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-XXXXXX:CH_STATUS_PROV::"
  # TICKETDISCOUNT = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-XXXXXX:TICKETDISCOUNT::"
  # TRAOFFLINE     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-XXXXXX:TRAOFFLINE::"
  # LEDGER_ENABLED = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Flags-XXXXXX:LEDGER_ENABLED::"

  # Wallet
  NEW_WALLET_SERVICE_URL               = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Wallet-UDrVOh:NEW_WALLET_SERVICE_URL::"
  URBICOINS_MAX                        = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Wallet-UDrVOh:URBICOINS_MAX::"
  WALLET_REWARD_RECONCILIATION_ENABLED = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Wallet-UDrVOh:WALLET_REWARD_RECONCILIATION_ENABLED::"
  WALLET_SERVICE_KEY                   = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Wallet-UDrVOh:WALLET_SERVICE_KEY::"
  X-Internal-Auth-Urbani               = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Wallet-UDrVOh:X-Internal-Auth-Urbani::"

  # spei-amounts
  AMOUNT_MIN = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/spei-amounts-EtKvPN:amountMin::"
  AMOUNT_MAX = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/spei-amounts-EtKvPN:amountMax::"

  EMAIL_SUBJECT_VERIFICATION = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Email-qoopBV:EMAIL_SUBJECT_VERIFICATION::"
  OTP_EXPIRATION_MINUTES     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Email-qoopBV:OTP_EXPIRATION_MINUTES::"

  FACIAL_API_KEY = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniAppMain/FacialConfig-hSK2xD:FACIAL_API_KEY::"
  FACIAL_API_URL = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniAppMain/FacialConfig-hSK2xD:FACIAL_API_URL::"

  GUARDSQUARE_PUBLIC_KEY_ANDROID  = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-CpdWCM:GUARDSQUARE_PUBLIC_KEY::"
  GUARDSQUARE_PRIVATE_KEY_ANDROID = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-CpdWCM:GUARDSQUARE_PRIVATE_KEY::"
  GUARDSQUARE_PRIVATE_KEY_IOS     = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-CpdWCM:GUARDSQUARE_PUBLIC_KEY::"
  GUARDSQUARE_PUBLIC_KEY_IOS      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-CpdWCM:GUARDSQUARE_PRIVATE_KEY::"
  GUARDSQUARE_NPM_TOKEN           = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-CpdWCM:GUARDSQUARE_NPM_TOKEN::"

  GUARDSQUARE_PUBLIC_KEY          = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-android-d1wnib:GUARDSQUARE_PUBLIC_KEY::"

  GUARDSQUARE_PUBLIC_KEY_IOS       = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-ios-JmyGl8:GUARDSQUARE_PUBLIC_KEY::"
  GUARDSQUARE_PRIVATE_KEY_IOS      = "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-ios-JmyGl8:GUARDSQUARE_PRIVATE_KEY::"
}

# The execution role may resolve exactly these ten secrets and nothing else.
extra_readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Misc-Ipg7u3",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Twilio-DADgk5",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DB-xxUFtk",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/FollowerDB-x8VjRo",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/DBStatic-5HJKek",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Cash-5fiOd1",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Crypto-av0brU",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniApp/Wallet-UDrVOh",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/spei-amounts-EtKvPN",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Email-qoopBV",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniAppMain/Payments-JW19fc",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/urbaniAppMain/FacialConfig-hSK2xD",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/IntegrityToken-fa49sV",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-CpdWCM",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-android-d1wnib",
  "arn:aws:secretsmanager:us-east-2:562974826616:secret:prod/UrbaniApp/Guardsquare-ios-JmyGl8",
]

# --- Secrets this app reads at RUNTIME, with its own task role ---------------
#
# Distinct from everything above. container_secrets and extra_readable_secret_arns
# grant the EXECUTION role, which resolves values once before the process starts.
# src/utils/aws/getSecrets.js calls GetSecretValue from inside the running
# container, which is the TASK role, and that had no Secrets Manager grant at
# all — hence "is not authorized to perform: secretsmanager:GetSecretValue".
readable_secret_prefixes = ["prod/UrbaniApp/", "prod/Financial/"]

# --- Application configuration --------------------------------------------
#
# src/config/configEnv.js resolves each runtime secret through an env var with a
# dev/ default, so an unset variable sends a QA task at another environment's
# secret. Granting prod/UrbaniApp/* above is not enough on its own — the names
# have to be redirected too.
#
# Only the two that have a QA group are set. The other four defaults point at
# secrets that do not exist in this account at all, under any prefix:
#
#   SECRET_GUIDELINES_NAME            prod/UrbaniApp/Guidelines
#   SECRET_EMAIL_NAME                 prod/UrbaniApp/Email
#   SECRET_AMOUNTS_NAME               prod/UrbaniApp/Amounts
#   SECRET_VERIFF_CREDENTIALS_NAME    prod/veriff-credentials/creds
#   SECRET_FIREBASE_CREDENTIALS_NAME  proyecto-ruta-f8800
#
# Create the QA groups and add the names here, or expect those code paths to
# fail at the point they are first exercised rather than at boot.

container_environment = {
  SECRET_TWILIO_NAME = "prod/UrbaniApp/Twilio"

  # Inside the VPC through Service Connect. The public
  # https://recharges-prod.urbani.io, still in prod/UrbaniApp/Integrations, went
  # out through the NAT gateway and Cloudflare refused it with a 403.
  URBANI_RECARGAS_BASE_URL = "http://recharges"

  # SES: send only. No AWS keys — the task role (below) provides credentials
  # via the container credential provider. From-address is any address at the
  # verified urbani.io identity (stacks/25-ses).
  AWS_REGION         = "us-east-2"
  AWS_SES_FROM_EMAIL = "no-reply@urbani.com.mx"
}

# ses:SendEmail / ses:SendRawEmail scoped to the urbani.io SES identity,
# attached to the TASK role. Deploy stacks/25-ses to prod first, then
# uncomment with the send_policy_arn output.
# extra_task_policy_arns = {
#   ses = "arn:aws:iam::562974826616:policy/urbaniprod-prod-ses-send"
# }

tags = {
  owner = "main-team"
}
