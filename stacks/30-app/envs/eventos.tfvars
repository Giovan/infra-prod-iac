# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/eventos.tfvars
#   cp backends/example.hcl.example backends/eventos.hcl
#   $EDITOR both, then: make app-apply APP=eventos
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "eventos"

# --- The image. This is the part that changes ------------------------------

container_image = "701179923456.dkr.ecr.us-east-2.amazonaws.com/urbaniqa/eventos:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:701179923456:repository/urbaniqa/eventos",
]

# The image listens on PORT, resolved below from qa/UrbaniApp/Misc like the
# other urbani apps on 8080, and its only health route is GET / ({ ok: true }).
container_port         = 8080
health_check_path      = "/"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 210

host_headers = ["eventos-qa.urbani.io"]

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
# eventos fetches some secrets itself at RUNTIME with its TASK role
# (SECRET_TWILIO_NAME = qa/UrbaniApp/Twilio, SECRET_WALLET_NAME =
# qa/UrbaniApp/Wallet below), so the task role needs GetSecretValue on that
# prefix — without it the app fails with "not authorized to perform:
# secretsmanager:GetSecretValue on qa/UrbaniApp/Wallet".
readable_secret_prefixes = ["qa/UrbaniApp/", "qa/UrbaniEventos/"]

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
# creating one. `make app-output APP=eventos` then prints the workflow to
# commit. Create a GitHub environment named "qa" with required reviewers; that
# is the manual gate, and the role trusts only jobs running inside it.
#
# github_repository = "eventos"

# --- Secrets -----------------------------------------------------------------
#
# urbani-eventos (NestJS) validates its environment with a zod schema at boot
# (src/config/env/env.validation.ts) and refuses to start when a required
# name is missing, so the names below have to be the ones that schema reads:
# DB_HOST, DB_PORT, DB_USER, DB_PASS, DB_NAME, AUTH_SECRET, APP_NODE_SECRET,
# R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY and R2_BUCKET_NAME.
# Anything else in the environment is ignored by the schema. Each value is
# resolved by the execution role before the process starts, so a missing or
# renamed key fails the deployment rather than the first request.
#
# The image also tries to load secrets itself at boot (AWS_SECRET_KEYS); with
# nothing granted to the task role that logs one warning and falls through to
# the injected environment, which is the intended path here.

container_secrets = {
  # Postgres: the "eventos" database on the primary instance, role eventos_app
  # (DBA.md), through eventos' own secret. It used to read media-manager's
  # Postgres secret, which names the media_manager database: the app booted,
  # then failed every query with relation "events" does not exist. The schema
  # is created by the TypeORM migrations, run once per database as a one-off
  # (DOCKER.md, "Running migrations"); nothing creates it on start.
  DB_NAME = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniEventos/Postgres-BbFUZO:DB_NAME::"
  DB_HOST = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniEventos/Postgres-BbFUZO:DB_HOST::"
  DB_PASS = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniEventos/Postgres-BbFUZO:DB_PASS::"
  DB_PORT = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniEventos/Postgres-BbFUZO:DB_PORT::"
  DB_USER = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniEventos/Postgres-BbFUZO:DB_USER::"
  # DB_SSL intentionally NOT injected: the secret's DB_SSL key is "false", which
  # the app's schema refuses against a real RDS host ("Refusing to connect to
  # RDS without encryption ... remove it so TLS stays on"). Omitting the var
  # leaves TLS on, which is what RDS requires. Re-add only for a local Postgres.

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
  # injected env var, and the external host/password no longer exist. There is
  # no REDIS_PASSWORD to inject either: the Valkey's only user is IAM-enabled,
  # and the image authenticates with a token it signs itself (see
  # container_environment below).

  # Misc
  AUTH_EXPIRES = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:AUTH_EXPIRES::"
  AUTH_SECRET  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:AUTH_SECRET::"
  # The guard verifies Bearer tokens issued by the main node app with this,
  # so it is that app's signing key: the same AUTH_SECRET main.tfvars injects.
  APP_NODE_SECRET           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:AUTH_SECRET::"
  LOG_LEVEL                 = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:LOG_LEVEL::"
  NODE_ENV                  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppEvents/Misc-rLbQQ2:NODE_ENV::"
  PORT                      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:PORT::"
  SENTRY_DSN                = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:SENTRY_DSN::"
  SENTRY_TRACES_SAMPLE_RATE = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:SENTRY_TRACES_SAMPLE_RATE::"
  TZ                        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:TZ::"
  JWT_EXPIRES_IN            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppEvents/Misc-rLbQQ2:JWT_EXPIRES_IN::"
  TYPEORM_CLI               = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppEvents/Misc-rLbQQ2:TYPEORM_CLI::"

  #SWAGGER
  SW_GENERATE  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppEvents/Misc-rLbQQ2:SW_GENERATE::"
  SW_HOST      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppEvents/Misc-rLbQQ2:SW_HOST::"
  SW_URL       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppEvents/Misc-rLbQQ2:SW_URL::"
  SW_KEY_TOKEN = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppEvents/Misc-rLbQQ2:SW_KEY_TOKEN::"

  # Firebase
  FIREBASE_KEYS            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Firebase-FbdLwW:FIREBASE_KEYS::"
  FIREBASE_SERVICE_ACCOUNT = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Firebase-FbdLwW:FIREBASE_SERVICE_ACCOUNT::"

  # R2
  R2_ACCOUNT_ID            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq:R2_ACCOUNT_ID::"
  R2_ACCESS_KEY_ID         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq:R2_ACCESS_KEY_ID::"
  R2_SECRET_ACCESS_KEY     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq:R2_SECRET_ACCESS_KEY::"
  R2_BUCKET_NAME           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq:R2_BUCKET::" # the schema's name for the R2_BUCKET key
  R2_REGION                = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq:R2_REGION::"
  R2_SIGNED_URL_EXPIRES_IN = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq:R2_SIGNED_URL_EXPIRES_IN::"

  # Integrations
  AMQP_URL     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:AMQP_URL::"
  INCT_TC      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:INCT_TC::"
  SMS_PROVIDER = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:SMS_PROVIDER::"
}

# The execution role may resolve exactly these ten secrets and nothing else.
extra_readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/StaticDB-zrMMDc",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Firebase-FbdLwW",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniEventos/Postgres-BbFUZO",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppEvents/Misc-rLbQQ2",
]

# --- Application configuration --------------------------------------------
#
# The database, cache and Kafka variables are injected automatically in the
# same form the platform's own service receives them. These are the extras.

container_environment = {
  SECRET_TWILIO_NAME = "qa/UrbaniApp/Twilio"

  # Give the app the explicit Postgres secret name so its SecretsManagerService
  # fetches "qa/UrbaniEventos/Postgres" verbatim. Without it the app constructs
  # the id from NODE_ENV and asks for "prod/UrbaniEventos/Postgres" (NODE_ENV is
  # production/prod), which does not exist and is outside the task-role grant —
  # AccessDenied at runtime. Same SECRET_*_NAME pattern as SECRET_TWILIO_NAME.
  SECRET_POSTGRES_NAME = "qa/UrbaniEventos/Postgres"

  # The platform Valkey only accepts ElastiCache IAM auth: a client that sends
  # a password, or none, is refused with "NOAUTH Authentication required".
  # Since 2026-10-01 the image signs a token per connection when REDIS_IAM_AUTH
  # is true (src/suppliers/redis/elasticache-iam.ts), for the cache client and
  # for BullMQ alike; REDIS_USER arrives from the platform. The cache name is
  # the replication group id the token is signed against, not the endpoint,
  # which is why both are needed. REDIS_HOST is the primary endpoint, the one
  # that follows a failover.
  REDIS_HOST           = "master.urbaniqa-qa-valkey.eaw2ez.use1.cache.amazonaws.com"
  REDIS_IAM_AUTH       = "true"
  REDIS_IAM_CACHE_NAME = "urbaniqa-qa-valkey"
}

tags = {
  owner = "eventos-team"
}
