# Template for one application. Copy, do not edit in place:
#
#   cp envs/example.tfvars.example envs/gps.tfvars
#   cp backends/example.hcl.example backends/gps.hcl
#   $EDITOR both, then: make app-apply APP=gps
#
# Only three things must change per app: the slug, the image, and the listener
# rule priority. Everything else has a working default.

app = "gps"

# --- The image. This is the part that changes ------------------------------

container_image = "701179923456.dkr.ecr.us-east-2.amazonaws.com/urbaniqa/gps:latest"

# Scopes the execution role to this repository instead of granting pull on
# every repository in the account. Leave empty only for a public image.
ecr_repository_arns = [
  "arn:aws:ecr:us-east-2:701179923456:repository/urbaniqa/gps",
]

# The image defaults to 3003, which is not one of the platform's
# alb_target_ports, so PORT in container_environment moves it to 8080.
container_port         = 8080
health_check_path      = "/health"
container_health_check = { runtime = "node" } # probed by ECS inside the task; see example.tfvars.example

# --- Routing ---------------------------------------------------------------
#
# Unique across every app on the shared load balancer. Keep the allocations in
# stacks/30-app/README.md; two apps with the same number is an apply failure
# for whichever runs second.

listener_rule_priority = 190

host_headers = ["gps-qa.urbani.io"]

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
container_user           = "1000:1000"
drop_linux_capabilities  = ["ALL"]

# kmz: KMZ_UPLOAD_DIR, baked into the image. The app probes it at boot and
# exits with EROFS when nothing is mounted there. Task-scoped, so uploads are
# lost when the task stops, which is fine: the app deletes each one once parsed.
writable_volumes = {
  tmp = "/tmp"
  kmz = "/app/src/kmz"
}

# Fargate mounts those volumes owned by root, which the same probe reports as
# EACCES. This chowns each to 1000:1000 before the app container starts.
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
# creating one. `make app-output APP=gps` then prints the workflow to
# commit. Create a GitHub environment named "qa" with required reviewers; that
# is the manual gate, and the role trusts only jobs running inside it.
#
# github_repository = "gps"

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
  # GPS
  PG_DB_GPS       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv:PG_DB_GPS::"
  PG_HOST_GPS     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv:PG_HOST_GPS::"
  PG_PORT_GPS     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv:PG_PORT_GPS::"
  PG_PASSWORD_GPS = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv:PG_PASSWORD_GPS::"
  PG_USER_GPS     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv:PG_USER_GPS::"

  # GPS READ
  PG_DB_READ       = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv:PG_DB_READ::"
  PG_HOST_READ     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv:PG_HOST_READ::"
  PG_PORT_READ     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv:PG_PORT_READ::"
  PG_PASSWORD_READ = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv:PG_PASSWORD_READ::"
  PG_USER_READ     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv:PG_USER_READ::"

  # Misc
  RADIUS        = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv:RADIUS::"
  WEBSOCKET_URL = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv:WEBSOCKET_URL::"

  # JWT_SECURITY
  APP_JWT_SECRET = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/AppSecurity-jY1gWO:APP_JWT_SECRET::"
  JWT_SECRET     = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/AppSecurity-jY1gWO:JWT_SECRET::"
  JWT_EXPIRES_IN = "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/AppSecurity-jY1gWO:JWT_EXPIRES_IN::"
}

# The execution role may resolve exactly these ten secrets and nothing else.
extra_readable_secret_arns = [
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniAppGPS/GPS-nUe6hv",
  "arn:aws:secretsmanager:us-east-2:701179923456:secret:qa/UrbaniMediaManager/AppSecurity-jY1gWO"
]

# --- Application configuration --------------------------------------------
#
# The database, cache and Kafka variables are injected automatically in the
# same form the platform's own service receives them. These are the extras.

# NODE_ENV (production) and KMZ_UPLOAD_DIR are baked into the image. ECS
# refuses a task definition where a name is both an environment variable and
# a secret, so nothing in container_secrets may be repeated here.
container_environment = {
  PORT = "8080" # must equal container_port
}

tags = {
  owner = "gps-team"
}
