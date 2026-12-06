# Observability proof of concept for qa. Everything has a working default;
# the knobs that decide cost and behaviour are listed so they are visible.

# Kill switch for the five-minute loop. false keeps everything built and
# stops the schedule: nothing is collected and no model is called.
collector_enabled  = true
collector_schedule = "rate(5 minutes)"

# Primary model, as an inference profile id. Anthropic models answer only
# once model access has been enabled in the Bedrock console; until then every
# call falls back to fallback_model_id, which the account can already use.
# Cheaper Anthropic option: us.anthropic.claude-haiku-4-5-20251001-v1:0
model_id          = "us.anthropic.claude-sonnet-4-5-20250929-v1:0"
fallback_model_id = "us.amazon.nova-pro-v1:0"

# Hard ceilings on model calls, independent of the budget alert.
max_model_calls_per_run = 5
max_model_calls_per_day = 120

# Monthly budget on Bedrock, Lambda, DynamoDB and API Gateway, notified to
# the platform alert topic; add addresses to be mailed directly.
poc_budget_usd = 100
budget_emails  = []

tags = {
  owner = "platform"
  poc   = "observability-assistant"
}
