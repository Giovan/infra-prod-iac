# API test runner for qa. Everything here has a working default; the file
# exists so the knobs are visible and so `make ci-apply ENV=qa` has something
# to point at.

# A run per completed ECS deployment, from whatever started it. The image
# pipelines also test their own deployments in a Test stage, so those are
# covered twice while this is on. Keep it on until every app deploys through
# a pipeline; a `make app-apply` is otherwise never tested.
run_on_deployment_events = true

# Full run of every app and tier, daily at 05:00 Monterrey. null disables.
schedule_expression = "cron(0 11 * * ? *)"

# Which tiers a run executes unless the caller overrides API_TEST_TIERS.
tiers = "health,public,authenticated"

# One alarm on the platform alert topic when a run fails.
alarm_on_failure = true

tags = {
  owner = "platform"
}
