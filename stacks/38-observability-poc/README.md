# 38-observability-poc: the AI troubleshooting assistant, as a proof of concept

The backend of the vendor proposal "Proactive Observability & AI
Troubleshooting Assistant" (v3.0), built in this account with this repo's
tools, on this account's real log sources. Five minutes after `make obs-apply`
it is collecting errors from every ECS application, asking Bedrock what they
mean, and storing evidence-based alerts the dashboard can read.

```
app log groups ─► EventBridge Scheduler (5 min) ─► collector Lambda
      (Logs Insights, ≤100 error lines) ─► Bedrock + Guardrails ─► writer Lambda
      (contract check, evidence grounding) ─► DynamoDB ─► read-only API ─► dashboard
```

## What it creates

| Proposal step | Proposal name | Here |
|---|---|---|
| 1 Logs & metrics | `/aws/elasticbeanstalk/urbani-app` | the ECS app log groups, `/aws/ecs/urbaniqa-qa-<app>/app`, discovered by prefix at run time |
| 2 Scheduler, rate(5m) | EventBridge Scheduler | `urbaniqa-qa-obs-collector` schedule, `rate(5 minutes)`, with a kill switch (`collector_enabled`) |
| 3 Collector | `UrbaniTelemetryCollectorFn` | `urbaniqa-qa-obs-collector` (Python 3.13, arm64, 256 MB) |
| 4 LLM analysis | Claude 3.5 Sonnet v2, temp 0, 1024 tokens, Nova fallback | Converse API, `model_id` then `fallback_model_id`, temperature 0, 1024 tokens |
| 5 Guardrails | `urbani-dpi-guardrail-v1` | `urbani-dpi-guardrail-v1`: PII and credential masking in and out, prompt-attack block on the log lines |
| 6 Alert writer | `UrbaniAlertWriterFn` | `urbaniqa-qa-obs-writer`, the only principal that writes the table; dead-letter queue and alarm |
| 7 Storage | `UrbaniAlerts`, PK `service_id`, SK `timestamp`, GSI `anomaly_type-index`, KMS | `urbaniqa-qa-obs-alerts`, same keys and index, own KMS key, TTL 90 days, on-demand |
| 9 Live logs API | API Gateway, `/logs/latest`, `x-api-key` | `urbaniqa-qa-obs-api`, stage `v1`: `/logs/latest`, `/alerts/latest`, `/services`, key + usage plan |
| 8 Dashboard | React SPA + Node API | not here: an application image, deployed through [`stacks/30-app`](../30-app) when it exists. This stack hands it the API, the key and a read-only IAM policy |
| Governance | IAM least privilege, KMS, CloudTrail, Budgets $50/$100 | per-function roles; one KMS key; the account trail from `15-account-security` already records everything; a $100 budget notifying at 50 % and 100 % |

Resource names carry the platform prefix like every other stack, so a later
deployment of the vendor's own stack into this account would not collide with
the proof of concept, and `make obs-destroy` removes all of it.

## Where it departs from the proposal, and why

- **Terraform, not CDK.** Everything else in this account is Terraform with
  one Makefile; a second IaC tool for one stack would cost more than it
  returns. The resource graph is the proposal's; the vendor can read this
  stack as the reference for their CDK one.
- **ECS, not Elastic Beanstalk.** This account has no Beanstalk environment.
  The collector watches the log groups the ecs-service module writes, and
  picks up a new application without a change here.
- **The model.** Claude 3.5 Sonnet v2 is no longer offered to this account.
  The default is Claude Sonnet 4.5 through its US inference profile, with
  Amazon Nova Pro as the fallback the proposal asks for. Anthropic models are
  *authorized* for the account but their use agreement has not been accepted
  (`aws bedrock get-foundation-model-availability` says `NOT_AVAILABLE`), so
  until someone does that once in the console the collector runs entirely on
  Nova and says so in every alert (`modelId`, `fallback_used`).
- **Two API routes the proposal does not list.** `/alerts/latest` and
  `/services`, because a dashboard that runs outside the account (the
  vendor's Docker setup) has no other way to read the table or to know which
  services exist, and an API key is safer to hand out than IAM credentials.
- **Three safeguards the proposal does not have.** Evidence grounding: the
  writer drops any quoted line that is not in the collected window and
  rejects an alert left without evidence. Pattern memory: the same error
  shape seen again within an hour bumps the alert's `occurrences` instead of
  asking the model again. A daily cap on model calls, enforced from the
  collector's own metric, independent of the budget.
- **The budget filters by service** (Bedrock, Lambda, DynamoDB, API Gateway)
  rather than by tag, because this linked account cannot activate cost
  allocation tags. Nothing else in the account uses the first three today.

## How a run goes

1. The schedule invokes the collector. It lists the log groups under the
   prefix (cached five minutes) and runs one Logs Insights query over all of
   them for the last `window_minutes` plus `overlap_seconds`, keeping the
   newest `max_lines` lines that match `error_pattern`.
2. No lines: the run logs `NO_ANOMALY_DETECTED` and stops. **No model call.**
   This is the grounding rule and the reason an idle QA costs cents.
3. Per service with lines, most lines first: a fingerprint of the error
   shapes is compared with that service's latest alert. Same shape within
   `recurrence_cooldown_minutes`: the writer bumps `occurrences` and
   `last_seen`; the model is not asked.
4. Otherwise, up to `max_model_calls_per_run` per run and
   `max_model_calls_per_day` per UTC day, the collector asks the model. The
   log lines travel as *guard content*, so the guardrail inspects them and
   not our instructions. Masked PII reaches the model masked.
5. The model answers one JSON object, either `NO_ANOMALY_DETECTED` with a
   reason, or a finding. The collector forwards findings (and anything it
   cannot parse) to the writer asynchronously.
6. The writer validates the finding against the contract below, reporting
   every reason at once; drops ungrounded evidence; stores the alert. A
   contract failure is logged and counted, never retried. A storage failure
   is retried twice and then parked in the dead-letter queue.
7. A guardrail intervention (a log line that read like a prompt attack) is
   stored as a `GUARDRAIL_INTERVENED` alert that points at the window, with
   the lines withheld.

Every function emits metrics in Embedded Metric Format under the
`UrbaniObservabilityPOC` namespace: `LinesCollected`, `ModelCalls`,
`FallbackCalls`, `Findings`, `NoAnomaly`, `Recurrences`,
`GuardrailInterventions`, `RejectedFindings`, `AlertsWritten`,
`AlertsBySeverity`, `InputTokens`, `OutputTokens`, and the API's `Requests`,
`Errors`, `DurationMs` per route.

## Prerequisites

One. **Bedrock model access for Anthropic**, done once per account in the
console: Bedrock → Model access → Modify model access → Anthropic → submit
the use-case form. It takes a few minutes. Until then the stack works on
Nova Pro. Check with the `model_access` command from `make obs-output`.

Nothing else: no VPC, no Beanstalk, no new trail.

## Running it

```sh
cp stacks/38-observability-poc/backends/example.hcl.example stacks/38-observability-poc/backends/qa.hcl
make obs-test                 # 30 unit tests of the contract, grounding, fingerprint, parser; no credentials
make obs-plan  ENV=qa
make obs-apply ENV=qa         # runs obs-test first
make obs-output
```

Then, from `make obs-output`'s `commands`:

- `run_collector_now`: one run by hand, with the summary on stdout.
- `tail_collector`, `tail_writer`: what each run did, one JSON line each.
- `last_alerts`: the newest alerts, as a table.
- `get_api_key`, `curl_logs`, `curl_alerts`: the dashboard's view.
- `pause_loop`: stop the schedule without an apply (or `collector_enabled = false` and apply).
- `model_calls_today`: where the day stands against the cap.

A change under `lambda/` ships with the next apply: the zips are rebuilt at
plan time and the function updates when their hash changes.

## The API

Base URL and key: `make obs-output` → `dashboard.api_base_url`,
`commands.get_api_key`. Header `x-api-key`. GET only. Throttled to
`api_rate_limit` requests a second and `api_monthly_quota` a month per key.

| Route | Parameters | Returns |
|---|---|---|
| `GET /logs/latest` | `minutes` (1–60, default 5), `service` (one or more slugs, comma-separated), `filter` (a term, matched case-insensitively), `limit` (≤1000, default 200) | the newest matching log events across the chosen services, newest first, with `window`, per-service counts and `truncated` |
| `GET /alerts/latest` | `hours` (1–720, default 24), `limit` (≤200, default 50), `service` **or** `anomaly_type` | the stored alerts, newest first |
| `GET /services` | none | the watched services, their log group, retention and `last_event_at` |

Every answer carries `"provenance": "live"` and a `source`
(`cloudwatch-logs` or `dynamodb`), which is the label the proposal wants
next to each value on the dashboard. Errors are `{"error": ...}` with 400,
404 (`unknown service`, listing the known ones), 405 or 500; the detail of a
500 is in the API function's log under the `request_id` returned.

## The alert record

Table keys are snake_case as in the proposal's table design; the body is
camelCase as in its `UrbaniIncidentAlert` contract.

| Attribute | Meaning |
|---|---|
| `service_id`, `timestamp` | table keys: the app slug and the end of the window, ISO 8601 UTC |
| `anomaly_type` | GSI key, UPPER_SNAKE_CASE from a short vocabulary (`DATABASE_CONNECTION_FAILURE`, `UPSTREAM_TIMEOUT`, `STARTUP_CRASH`, …, `OTHER`) |
| `alertId`, `severity`, `summary`, `probableCause`, `evidence[]`, `recommendedActions[]`, `confidence`, `modelId` | the contract. `severity` ∈ LOW, MEDIUM, HIGH, CRITICAL; `confidence` 0–1; every `evidence` string comes from the collected window |
| `recurring`, `occurrences`, `first_seen`, `last_seen`, `fingerprint` | pattern memory |
| `window_start`, `window_end`, `log_group`, `line_count`, `ungrounded_evidence_dropped` | what was analysed |
| `requested_model_id`, `fallback_used`, `usage`, `latency_ms`, `guardrail` | provenance of the analysis: which model really answered, tokens, what the guardrail did |
| `expires_at` | TTL, `alert_ttl_days` after the alert (0 disables) |

A model answer that is not a complete alert is not stored. It is logged by
the writer with `result: REJECTED` and the reasons, and counted in
`RejectedFindings`.

## Attaching the dashboard

The dashboard is an application. When its image exists, deploy it like any
other through `stacks/30-app` (own tfvars, host rule, pipeline unit), and in
its tfvars attach the read-only policy this stack outputs:

```hcl
extra_task_policy_arns = { observability = "<dashboard.readonly_policy_arn>" }
container_environment = {
  LOGS_API_BASE_URL = "<dashboard.api_base_url>"
  ALERTS_TABLE      = "urbaniqa-qa-obs-alerts"
  GUARDRAIL_ID      = "<observability.guardrail.id>"
}
```

With that policy the Node API can read the table and the log groups
directly and run the AI log chatbot against Bedrock through the same
guardrail; the HTTP API is for a dashboard that runs outside the account.
The API key belongs in a secret, never in the browser bundle.

## Cost

Idle QA (no error lines most windows): a few USD a month, dominated by the
KMS key (1 USD) and alarms. The variable part is model calls, and it is
bounded three ways: no lines → no call; one call per service per error shape
per hour; `max_model_calls_per_day`.

| Item | Rate | At the defaults |
|---|---|---|
| Sonnet 4.5 call, ~6k input + ~500 output tokens | 3 / 15 USD per M tokens | ≈ 0.03 USD |
| Haiku 4.5, same call | 1 / 5 USD per M | ≈ 0.01 USD |
| Nova Pro, same call | 0.8 / 3.2 USD per M | ≈ 0.007 USD |
| 120 Sonnet calls a day, every day | | ≈ 110 USD a month, the worst case the cap allows |
| Lambda: 288 runs/day + writes + API | | inside the free tier |
| Logs Insights, 5-minute windows over 21 groups | 0.005 USD per GB scanned | well under 1 USD |
| DynamoDB on-demand, API Gateway REST | | under 1 USD |

The budget notifies the platform alert topic at 50 USD and 100 USD actual and
at a 100 USD forecast. To spend less, set `model_id` to Haiku 4.5 or lower
`max_model_calls_per_day`; to spend nothing, `collector_enabled = false`.

## Operating it

- **Pause**: `collector_enabled = false` and apply, or the `pause_loop`
  command. Everything stays built; the API keeps answering.
- **Too noisy or too quiet**: `error_pattern` decides what counts as an error
  line. Ask `/logs/latest?filter=error` to see what the apps actually write.
- **Rotate the API key**: `terraform taint aws_api_gateway_api_key.dashboard`
  and apply; the usage plan follows.
- **Change the guardrail**: edit `guardrail.tf`; the apply publishes a new
  version and the collector picks it up.
- **Remove it**: `make obs-destroy ENV=qa`. The KMS key waits seven days.
- **Read the functions' logs**: they are JSON lines; in Logs Insights,
  `fields ts, level, result, service_id, reasons | filter level = "warning"`.

## Known limits

- One region, one account, log groups only: no metrics ingestion, no ALB
  access logs. The proposal's "metrics endpoint" is a next step.
- The API has no execution logging in API Gateway (that needs an
  account-level CloudWatch role); each request is logged by the Lambda with
  the key id and source address instead.
- `/alerts/latest` without `service` or `anomaly_type` scans the table.
  Fine at proof-of-concept size; add a day-bucket index before it is not.
- Evidence grounding is lexical. A line the guardrail masked heavily can be
  dropped as ungrounded; the count is stored as
  `ungrounded_evidence_dropped` so it is visible when it happens.
