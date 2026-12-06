# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/media-manager.tfvars
#   cp backends/example.hcl.example backends/media-manager.hcl
#   $EDITOR both, then: make app-apply APP=media-manager
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "media-manager"

# --- The image. This is the part that changes ------------------------------

container_image = "701179923456.dkr.ecr.us-east-2.amazonaws.com/urbaniqa/media-manager:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:701179923456:repository/urbaniqa/media-manager",
]

container_port         = 8080
health_check_path      = "/healthz"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 200

host_headers = ["media-manager-qa.urbani.io"]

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
enable_cache_access = true # Redis comes from qa/UrbaniApp/Redis; the platform Valkey needs IAM auth this app does not speak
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
  # Postgres
  DB_NAME = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Postgres-R99UE1:DB_NAME::"
  DB_HOST = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Postgres-R99UE1:DB_HOST::"
  DB_PASS = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Postgres-R99UE1:DB_PASS::"
  DB_PORT = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Postgres-R99UE1:DB_PORT::"
  DB_USER = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Postgres-R99UE1:DB_USER::"

  # Redis
  # Redis: removed. The external redis.io secret (qa/UrbaniApp/Redis) was a
  # temporary cross-account fix and has been deleted. This app does not use a
  # cache here; if one is needed, move to the in-VPC Valkey via
  # enable_cache_access = true (requires the app image to speak ElastiCache IAM
  # auth), as main does.

  # Misc
  NODE_ENV                       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Misc-Ki85Bf:NODE_ENV::"
  CAMPAIGN_DAILY_SAFETY_FACTOR   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Misc-Ki85Bf:CAMPAIGN_DAILY_SAFETY_FACTOR::"
  CAMPAIGN_TOTAL_SAFETY_FACTOR   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Misc-Ki85Bf:CAMPAIGN_TOTAL_SAFETY_FACTOR::"
  CAMPAIGN_NEAR_CAP_BAND_PCT     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Misc-Ki85Bf:CAMPAIGN_NEAR_CAP_BAND_PCT::"
  CAMPAIGN_PACING_ENABLED        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Misc-Ki85Bf:CAMPAIGN_PACING_ENABLED::"
  CAMPAIGN_PACING_HOURLY_WEIGHTS = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Misc-Ki85Bf:CAMPAIGN_PACING_HOURLY_WEIGHTS::"
  CAMPAIGN_PACING_MIN_WINDOW_PCT = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Misc-Ki85Bf:CAMPAIGN_PACING_MIN_WINDOW_PCT::"

  LOG_LEVEL = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:LOG_LEVEL::"
  PORT      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:PORT::"
  TZ        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma:TZ::"

  # PrismaDB
  PRISMA_DB_USER      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/PrismaDB-rPyIUR:PRISMA_DB_USER::"
  PRISMA_DB_PASS      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/PrismaDB-rPyIUR:PRISMA_DB_PASS::"
  PRISMA_DB_HOST      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/PrismaDB-rPyIUR:PRISMA_DB_HOST::"
  PRISMA_DATABASE_URL = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/PrismaDB-rPyIUR:PRISMA_DATABASE_URL::"
  PRISMA_DB_NAME      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/PrismaDB-rPyIUR:PRISMA_DB_NAME::"
  PRISMA_DB_PORT      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/PrismaDB-rPyIUR:PRISMA_DB_PORT::"

  # JWT_SECURITY
  APP_JWT_SECRET       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/AppSecurity-jY1gWO:APP_JWT_SECRET::"
  JWT_SECRET           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/AppSecurity-jY1gWO:JWT_SECRET::"
  JWT_EXPIRES_IN       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/AppSecurity-jY1gWO:JWT_EXPIRES_IN::"
  SYNC_METRICS_API_KEY = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/AppSecurity-jY1gWO:SYNC_METRICS_API_KEY::"
  METRICS_JWT_SECRET   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/AppSecurity-jY1gWO:METRICS_JWT_SECRET::"

  # R2
  R2_ACCOUNT_ID            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq:R2_ACCOUNT_ID::"
  R2_ACCESS_KEY_ID         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq:R2_ACCESS_KEY_ID::"
  R2_SECRET_ACCESS_KEY     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq:R2_SECRET_ACCESS_KEY::"
  R2_BUCKET                = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq:R2_BUCKET::"
  R2_REGION                = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq:R2_REGION::"
  R2_SIGNED_URL_EXPIRES_IN = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq:R2_SIGNED_URL_EXPIRES_IN::"

  # Crypto
  AES_IV  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Crypto-vnSAlP:AES_IV::"
  AES_KEY = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Crypto-vnSAlP:AES_KEY::"

  # Integrations
  RABBITMQ_URL = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Misc-Ki85Bf:RABBITMQ_URL::"
  AMQP_URL     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Misc-Ki85Bf:AMQP_URL::"
  URL_APP_DEV  = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC:URL_APP_DEV::"

  # Flags
  CAMP_RA        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:CAMP_RA::"
  CAMP_RM        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:CAMP_RM::"
  CF_EMAIL       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:CF_EMAIL::"
  CF_KEY         = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:CF_KEY::"
  CH_STATUS_PROV = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:CH_STATUS_PROV::"
  TRAOFFLINE     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ:TRAOFFLINE::"
}

# The execution role may resolve exactly these secrets and nothing else.
extra_readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Misc-q6ETma",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Crypto-vnSAlP",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Integrations-I5VOtC",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Flags-BUAFHQ",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/AppSecurity-jY1gWO",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/R2-cjhIXq",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Postgres-R99UE1",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/PrismaDB-rPyIUR",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/Misc-Ki85Bf",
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
# OFF by default, because this account builds its images with CodePipeline
# (tools/ecr-pipelines) rather than GitHub Actions. Uncommenting this without
# first setting github_organization on the platform fails the plan, by design.
#
# Turn it on only if a GitHub Actions workflow should build and deploy this app
# instead. Then: set enable_github_oidc and github_organization in
# stacks/20-workload/envs/qa.tfvars, apply the platform, and uncomment below.
# The app gets a <name>-deploy role a workflow assumes through OIDC — no access
# key anywhere, which is also the only option, since the workload SCP denies
# creating one. `make app-output APP=media-manager` then prints the workflow to
# commit. Create a GitHub environment named "qa" with required reviewers; that
# is the manual gate, and the role trusts only jobs running inside it.
#
# github_repository = "media-manager"

# --- Application configuration --------------------------------------------
#
# The database, cache and Kafka variables are injected automatically in the
# same form the platform's own service receives them. These are the extras.

container_environment = {
  REDIS_HOST           = "master.urbaniqa-qa-valkey.eaw2ez.use1.cache.amazonaws.com"
  REDIS_IAM_AUTH       = "true"
  REDIS_IAM_CACHE_NAME = "urbaniqa-qa-valkey"

  # RDS runs with rds.force_ssl = 1. Unset, TypeORM uses TLS only when
  # NODE_ENV is "production" and Prisma takes PRISMA_DATABASE_URL as-is, so
  # either pool can be refused as plaintext.
  DB_REQUIRE_TLS        = "true"
  PRISMA_DB_REQUIRE_TLS = "true"

  # NOTE on RabbitMQ: the app hardcodes durable:true for main_queue in
  # src/rabbitmq/rabbitmq.config.ts (it does NOT read RABBITMQ_DURABLE for the
  # consumer queue). The existing CloudAMQP queue in vhost dxnvptfq is
  # durable:false, so boot fails with 406 PRECONDITION_FAILED. Fix is broker-
  # side: delete main_queue so the app recreates it durable. Setting
  # RABBITMQ_DURABLE here does nothing for that queue.
}

tags = {
  owner = "media-manager-team"
}
