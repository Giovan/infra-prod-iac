# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/wallet.tfvars
#   cp backends/example.hcl.example backends/wallet.hcl
#   $EDITOR both, then: make app-apply APP=wallet
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "wallet"

# --- The image. This is the part that changes ------------------------------

container_image = "701179923456.dkr.ecr.us-east-2.amazonaws.com/urbaniqa/wallet:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:701179923456:repository/urbaniqa/wallet",
]

# The image listens on PORT (3000 in its Dockerfile) and serves /health.
# PORT in container_environment moves it to 8080, which keeps the target
# group as it is: the module names it fixedly, so a port change cannot be
# applied in place.
container_port         = 8080
health_check_path      = "/health"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 230

host_headers = ["wallet-qa.urbani.io"]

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
# creating one. `make app-output APP=wallet` then prints the workflow to
# commit. Create a GitHub environment named "qa" with required reviewers; that
# is the manual gate, and the role trusts only jobs running inside it.
#
# github_repository = "wallet"

# --- Secrets -----------------------------------------------------------------
#
# urbani-wallet (NestJS) reads its database settings as DB_HOST, DB_PORT,
# DB_USERNAME, DB_PASSWORD and DB_NAME and falls back to localhost for any
# that is missing. The libpq PG* names do nothing here: TypeORM passes every
# value explicitly, so pg never consults them. Host, port and database come
# from qa/UrbaniApp/DB, so the wallet uses the same instance and database as
# the main app; the credential is the RDS master user rather than that
# group's own PGUSER/PGPASSWORD. Each value is resolved by the execution role
# before the process starts, so a missing or renamed key fails the deployment
# rather than the first request.

container_secrets = {
  # DB
  DB_NAME     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_NAME::"
  DB_HOST     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_HOST::"
  DB_PASSWORD = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_PASSWORD::"
  DB_PORT     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_PORT::"
  # PGRDHOST            = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/DB-mE6JZS:PGRDHOST::"
  DB_USERNAME = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_USERNAME::"

  # WALLET
  WALLET_SERVICE_KEY           = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:WALLET_SERVICE_KEY::"
  URBICOINS_REWARD_AMOUNT      = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:URBICOINS_REWARD_AMOUNT::"
  URBICOINS_CLAIM_WINDOW_HOURS = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:URBICOINS_CLAIM_WINDOW_HOURS::"
  DEBUG                        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DEBUG::"
  DB_LOGGING                   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_LOGGING::"
  DB_SSL                       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_SSL::"
  DB_SSL_REJECT_UNAUTHORIZED   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_SSL_REJECT_UNAUTHORIZED::"

  # Wallet
  NEW_WALLET_SERVICE_URL               = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:NEW_WALLET_SERVICE_URL::"
  URBICOINS_MAX                        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:URBICOINS_MAX::"
  WALLET_REWARD_RECONCILIATION_ENABLED = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:WALLET_REWARD_RECONCILIATION_ENABLED::"
  WALLET_SERVICE_KEY                   = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:WALLET_SERVICE_KEY::"
  X-Internal-Auth-Urbani               = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C:X-Internal-Auth-Urbani::"

  # DB_SYNCHRONIZE is deliberately not set. ConfigService hands the app a
  # string, and TypeORM treats any non-empty string, "false" included, as
  # synchronize on, which would alter the shared database's tables to match
  # this app's entities at every start. Set it only to bootstrap an empty
  # database, then remove it again.
  # DB_SYNCHRONIZE = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl:DB_SYNCHRONIZE::"
}

# The execution role may resolve exactly these three secrets and nothing else.
extra_readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniWallet/urbicoins-0cDGMl",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniApp/Wallet-T2pT6C",
]

# --- Application configuration --------------------------------------------
#
# The database, cache and Kafka variables are injected automatically in the
# same form the platform's own service receives them. These are the extras.

container_environment = {
  PORT      = "8080" # must equal container_port
  LOG_LEVEL = "debug"
}

tags = {
  owner = "wallet-team"
}
