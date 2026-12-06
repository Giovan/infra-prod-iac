"""UrbaniTelemetryCollectorFn (proposal step 3, with step 4 inside).

Every run, started by the EventBridge schedule:

  1. finds the application log groups (by prefix, so a new app is picked up
     without a deploy of this stack);
  2. runs one Logs Insights query over them for the last window, keeping at
     most MAX_LINES lines that match the error pattern;
  3. with no matching lines, stops: NO_ANOMALY_DETECTED and no model call,
     which is both the grounding rule and the main cost control;
  4. per service with lines: fingerprints them, and when the same fingerprint
     was alerted within the cooldown, records a recurrence instead of asking
     the model again;
  5. otherwise asks Bedrock (through the guardrail) for a strict-JSON finding
     and hands it to the alert writer, which validates and stores it.

Reads only. The only write it performs is the asynchronous invocation of the
writer function.
"""

from __future__ import annotations

import json
import os
import time
from datetime import datetime, timedelta, timezone

import boto3
from boto3.dynamodb.conditions import Key
from botocore.config import Config
from botocore.exceptions import ClientError

import obs_common as oc


def _env(name, default=None):
    v = os.environ.get(name)
    return v if v not in (None, "") else default


LOG_GROUP_PREFIX = _env("LOG_GROUP_PREFIX", "")
LOG_GROUP_SUFFIX = _env("LOG_GROUP_SUFFIX", "")
LOG_GROUPS = [g for g in (_env("LOG_GROUPS", "") or "").split(",") if g]
WINDOW_MINUTES = int(_env("WINDOW_MINUTES", "5"))
OVERLAP_SECONDS = int(_env("OVERLAP_SECONDS", "60"))
MAX_LINES = int(_env("MAX_LINES", "100"))
MAX_LINE_CHARS = int(_env("MAX_LINE_CHARS", "400"))
ERROR_PATTERN = _env("ERROR_PATTERN", "(?i)(error|exception|fatal)")

MODEL_ID = _env("MODEL_ID")
FALLBACK_MODEL_ID = _env("FALLBACK_MODEL_ID")
MAX_TOKENS = int(_env("MAX_TOKENS", "1024"))
TEMPERATURE = float(_env("TEMPERATURE", "0"))
TOP_P = float(_env("TOP_P", "1"))
GUARDRAIL_ID = _env("GUARDRAIL_ID")
GUARDRAIL_VERSION = _env("GUARDRAIL_VERSION", "DRAFT")

TABLE_NAME = _env("TABLE_NAME")
WRITER_FUNCTION_NAME = _env("WRITER_FUNCTION_NAME")
MAX_MODEL_CALLS_PER_RUN = int(_env("MAX_MODEL_CALLS_PER_RUN", "5"))
MAX_MODEL_CALLS_PER_DAY = int(_env("MAX_MODEL_CALLS_PER_DAY", "120"))
RECURRENCE_COOLDOWN_MINUTES = int(_env("RECURRENCE_COOLDOWN_MINUTES", "60"))
METRIC_NAMESPACE = _env("METRIC_NAMESPACE", "UrbaniObservabilityPOC")

_DIMENSIONS = {"Function": "collector"}

logs = boto3.client("logs")
bedrock = boto3.client("bedrock-runtime", config=Config(read_timeout=70, connect_timeout=5,
                                                        retries={"max_attempts": 2, "mode": "standard"}))
cloudwatch = boto3.client("cloudwatch")
lambda_client = boto3.client("lambda")
table = boto3.resource("dynamodb").Table(TABLE_NAME) if TABLE_NAME else None

_group_cache = {"at": 0.0, "groups": []}


# ---------------------------------------------------------------------------
# Log groups and the Insights query
# ---------------------------------------------------------------------------

def resolve_log_groups() -> list[str]:
    if LOG_GROUPS:
        return LOG_GROUPS
    if time.time() - _group_cache["at"] < 300 and _group_cache["groups"]:
        return _group_cache["groups"]
    found = []
    paginator = logs.get_paginator("describe_log_groups")
    kwargs = {"logGroupNamePrefix": LOG_GROUP_PREFIX} if LOG_GROUP_PREFIX else {}
    for page in paginator.paginate(**kwargs):
        for g in page.get("logGroups", []):
            name = g["logGroupName"]
            if LOG_GROUP_SUFFIX and not name.endswith(LOG_GROUP_SUFFIX):
                continue
            found.append(name)
    _group_cache.update(at=time.time(), groups=sorted(found))
    return _group_cache["groups"]


def run_insights(groups: list[str], start: datetime, end: datetime, deadline: float) -> tuple[list[dict], dict]:
    query = (
        "fields @timestamp, @message, @log"
        f" | filter @message like /{ERROR_PATTERN}/"
        " | sort @timestamp desc"
        f" | limit {MAX_LINES}"
    )
    rows, statuses = [], {}
    for i in range(0, len(groups), 50):  # Insights accepts up to 50 log groups per query
        chunk = groups[i:i + 50]
        query_id = logs.start_query(
            logGroupNames=chunk,
            startTime=int(start.timestamp()),
            endTime=int(end.timestamp()),
            queryString=query,
            limit=MAX_LINES,
        )["queryId"]
        status, result = "Running", {}
        while time.time() < deadline:
            result = logs.get_query_results(queryId=query_id)
            status = result.get("status", "Unknown")
            if status in ("Complete", "Failed", "Cancelled", "Timeout", "Unknown"):
                break
            time.sleep(1)
        if status != "Complete":
            try:
                logs.stop_query(queryId=query_id)
            except ClientError:
                pass
            oc.log(level="warning", msg="insights query did not complete; using partial results",
                   status=status, groups=len(chunk))
        statuses[query_id] = status
        rows.extend(result.get("results", []))
    parsed = oc.parse_insights_rows(rows, LOG_GROUP_PREFIX, LOG_GROUP_SUFFIX, MAX_LINE_CHARS)
    return parsed[:MAX_LINES], statuses


# ---------------------------------------------------------------------------
# Pattern memory and the daily cap
# ---------------------------------------------------------------------------

def last_alert(service_id: str) -> dict | None:
    if table is None:
        return None
    try:
        items = table.query(
            KeyConditionExpression=Key("service_id").eq(service_id),
            ScanIndexForward=False,
            Limit=1,
        ).get("Items", [])
    except ClientError as e:
        oc.log(level="warning", msg="pattern memory read failed", service_id=service_id,
               error=e.response.get("Error", {}).get("Code"))
        return None
    if not items:
        return None
    item = items[0]
    return {
        "timestamp": item.get("timestamp"),
        "anomaly_type": item.get("anomaly_type"),
        "severity": item.get("severity"),
        "summary": item.get("summary"),
        "fingerprint": item.get("fingerprint"),
        "last_seen": item.get("last_seen") or item.get("timestamp"),
    }


def within_cooldown(previous: dict, now: datetime) -> bool:
    seen = oc.parse_iso(previous.get("last_seen") or "")
    return seen is not None and (now - seen) < timedelta(minutes=RECURRENCE_COOLDOWN_MINUTES)


def model_calls_today(now: datetime) -> int:
    """Sum of this function's ModelCalls metric since midnight UTC. The
    metric is emitted by this function in EMF, so the cap needs no table."""
    midnight = now.replace(hour=0, minute=0, second=0, microsecond=0)
    try:
        resp = cloudwatch.get_metric_statistics(
            Namespace=METRIC_NAMESPACE,
            MetricName="ModelCalls",
            Dimensions=[{"Name": k, "Value": v} for k, v in _DIMENSIONS.items()],
            StartTime=midnight,
            EndTime=now,
            Period=86400,
            Statistics=["Sum"],
        )
    except ClientError as e:
        oc.log(level="warning", msg="daily cap lookup failed; continuing without it",
               error=e.response.get("Error", {}).get("Code"))
        return 0
    return int(sum(dp.get("Sum", 0) for dp in resp.get("Datapoints", [])))


# ---------------------------------------------------------------------------
# The model
# ---------------------------------------------------------------------------

def _guardrail_actions(trace: dict) -> list[str]:
    """Flatten the guardrail trace into 'filter:action' pairs, for the alert."""
    found = set()

    def walk(node):
        if isinstance(node, dict):
            if "action" in node and node.get("action") not in (None, "NONE"):
                label = node.get("type") or node.get("name") or node.get("match") or "policy"
                found.add(f"{label}:{node['action']}")
            for v in node.values():
                walk(v)
        elif isinstance(node, list):
            for v in node:
                walk(v)

    walk(trace.get("guardrail", {}) if isinstance(trace, dict) else {})
    return sorted(found)


def converse(instructions: str, evidence: str) -> dict:
    """One Converse call, falling back to the second model when the first
    cannot be used (no access yet, throttled, not in this region)."""
    messages = [{"role": "user", "content": [
        {"text": instructions},
        {"guardContent": {"text": {"text": evidence, "qualifiers": ["guard_content"]}}},
    ]}]
    inference = {"maxTokens": MAX_TOKENS, "temperature": TEMPERATURE}
    if TOP_P < 1.0:  # recent Claude models reject temperature and topP together
        inference["topP"] = TOP_P
    guardrail = {"guardrailIdentifier": GUARDRAIL_ID, "guardrailVersion": GUARDRAIL_VERSION, "trace": "enabled"}

    candidates = [m for m in (MODEL_ID, FALLBACK_MODEL_ID) if m]
    candidates = list(dict.fromkeys(candidates))
    last_error = None
    for index, model_id in enumerate(candidates):
        started = time.time()
        try:
            resp = bedrock.converse(
                modelId=model_id,
                system=[{"text": oc.SYSTEM_PROMPT}],
                messages=messages,
                inferenceConfig=inference,
                guardrailConfig=guardrail,
            )
        except ClientError as e:
            code = e.response.get("Error", {}).get("Code", "ClientError")
            last_error = f"{model_id}: {code}: {e.response.get('Error', {}).get('Message', '')[:200]}"
            oc.log(level="warning", msg="model call failed", model_id=model_id, error=code,
                   fallback_available=index + 1 < len(candidates))
            continue
        content = resp.get("output", {}).get("message", {}).get("content", [])
        text = "".join(b.get("text", "") for b in content if isinstance(b, dict))
        return {
            "model_id": model_id,
            "fallback_used": index > 0,
            "stop_reason": resp.get("stopReason"),
            "text": text,
            "usage": {k: int(v) for k, v in (resp.get("usage") or {}).items() if isinstance(v, (int, float))},
            "latency_ms": int((time.time() - started) * 1000),
            "guardrail_actions": _guardrail_actions(resp.get("trace") or {}),
        }
    raise RuntimeError(f"no model answered: {last_error}")


def invoke_writer(payload: dict):
    lambda_client.invoke(
        FunctionName=WRITER_FUNCTION_NAME,
        InvocationType="Event",
        Payload=json.dumps(payload, default=str).encode("utf-8"),
    )


# ---------------------------------------------------------------------------
# Handler
# ---------------------------------------------------------------------------

def lambda_handler(event, context):
    run_started = time.time()
    now = datetime.now(timezone.utc).replace(microsecond=0)
    window_start = now - timedelta(minutes=WINDOW_MINUTES, seconds=OVERLAP_SECONDS)
    remaining = context.get_remaining_time_in_millis() / 1000.0 if context else 120.0
    insights_deadline = time.time() + max(10.0, remaining - 50.0)

    counters = {
        "LinesCollected": 0, "ServicesWithLines": 0, "ModelCalls": 0, "FallbackCalls": 0,
        "Findings": 0, "NoAnomaly": 0, "Recurrences": 0, "GuardrailInterventions": 0,
        "SkippedRunCap": 0, "SkippedDailyCap": 0, "ModelErrors": 0,
        "InputTokens": 0, "OutputTokens": 0,
    }
    summary = {"window": {"start": oc.to_iso(window_start), "end": oc.to_iso(now)}, "services": {}}

    try:
        groups = resolve_log_groups()
        summary["log_groups"] = len(groups)
        if not groups:
            oc.log(level="warning", msg="no log groups matched", prefix=LOG_GROUP_PREFIX, suffix=LOG_GROUP_SUFFIX)
            summary["result"] = "NO_LOG_GROUPS"
            return summary

        rows, statuses = run_insights(groups, window_start, now, insights_deadline)
        summary["insights"] = statuses
        by_service = oc.group_by_service(rows)
        counters["LinesCollected"] = len(rows)
        counters["ServicesWithLines"] = len(by_service)

        if not rows:
            summary["result"] = oc.NO_ANOMALY
            summary["reason"] = "no log line matched the error pattern in the window"
            oc.log(level="info", result=oc.NO_ANOMALY, reason=summary["reason"], log_groups=len(groups))
            return summary

        calls_today = model_calls_today(now)
        daily_budget = max(0, MAX_MODEL_CALLS_PER_DAY - calls_today)
        summary["model_calls_today_before_run"] = calls_today

        for service_id, lines in by_service.items():
            messages = [l["message"] for l in lines]
            fp = oc.fingerprint(messages)
            previous = last_alert(service_id)
            entry = {"lines": len(lines), "fingerprint": fp}
            summary["services"][service_id] = entry

            if previous and previous.get("fingerprint") == fp and within_cooldown(previous, now):
                invoke_writer({
                    "kind": "recurrence",
                    "service_id": service_id,
                    "timestamp": previous["timestamp"],
                    "seen_at": oc.to_iso(now),
                    "line_count": len(lines),
                })
                counters["Recurrences"] += 1
                entry["outcome"] = "recurrence"
                entry["of_alert"] = previous["timestamp"]
                continue

            if counters["ModelCalls"] >= MAX_MODEL_CALLS_PER_RUN:
                counters["SkippedRunCap"] += 1
                entry["outcome"] = "skipped_run_cap"
                continue
            if counters["ModelCalls"] >= daily_budget:
                counters["SkippedDailyCap"] += 1
                entry["outcome"] = "skipped_daily_cap"
                continue

            instructions, evidence = oc.build_user_blocks(
                service_id, lines[0]["log_group"], summary["window"]["start"], summary["window"]["end"],
                lines, previous,
            )
            counters["ModelCalls"] += 1
            try:
                answer = converse(instructions, evidence)
            except RuntimeError as e:
                counters["ModelErrors"] += 1
                entry["outcome"] = "model_error"
                entry["error"] = str(e)[:300]
                oc.log(level="error", msg="model error", service_id=service_id, error=str(e)[:300])
                continue

            counters["InputTokens"] += answer["usage"].get("inputTokens", 0)
            counters["OutputTokens"] += answer["usage"].get("outputTokens", 0)
            if answer["fallback_used"]:
                counters["FallbackCalls"] += 1
            entry["model_id"] = answer["model_id"]
            entry["stop_reason"] = answer["stop_reason"]

            payload = {
                "kind": "finding",
                "service_id": service_id,
                "log_group": lines[0]["log_group"],
                "window": summary["window"],
                "line_count": len(lines),
                "lines": messages,
                "fingerprint": fp,
                "model_id": answer["model_id"],
                "requested_model_id": MODEL_ID,
                "fallback_used": answer["fallback_used"],
                "guardrail": {
                    "id": GUARDRAIL_ID, "version": GUARDRAIL_VERSION,
                    "stop_reason": answer["stop_reason"], "actions": answer["guardrail_actions"],
                },
                "usage": answer["usage"],
                "latency_ms": answer["latency_ms"],
                "previous_alert": {k: previous.get(k) for k in ("timestamp", "anomaly_type")} if previous else None,
                "collector_request_id": getattr(context, "aws_request_id", None),
            }

            if answer["stop_reason"] == "guardrail_intervened":
                counters["GuardrailInterventions"] += 1
                payload["grounding"] = "skip"
                payload["model_output"] = {
                    "anomaly": "DETECTED",
                    "anomaly_type": oc.GUARDRAIL_INTERVENED,
                    "severity": "MEDIUM",
                    "summary": f"Bedrock Guardrails blocked the analysis of {len(lines)} log lines from {service_id}.",
                    "probableCause": "The log window contained content the guardrail refuses to process, "
                                     "typically text that looks like a prompt injection. The lines were not analysed.",
                    "evidence": [f"{l['timestamp']} line withheld; guardrail actions: "
                                 f"{', '.join(answer['guardrail_actions']) or 'blocked'}" for l in lines[:3]],
                    "recommendedActions": [
                        f"Open {lines[0]['log_group']} for {summary['window']['start']} to {summary['window']['end']} and read the lines directly.",
                        "If the content is legitimate application output, tune the error pattern or the guardrail strength.",
                    ],
                    "confidence": 0.5,
                }
                invoke_writer(payload)
                counters["Findings"] += 1
                entry["outcome"] = "guardrail_intervened"
                continue

            payload["model_output"] = answer["text"]
            try:
                parsed = oc.extract_json(answer["text"])
            except oc.ContractError:
                parsed = None  # the writer rejects it with reasons; forward so the rejection is recorded
            if parsed is not None and oc.is_no_anomaly(parsed):
                counters["NoAnomaly"] += 1
                entry["outcome"] = oc.NO_ANOMALY
                entry["reason"] = str(parsed.get("reason", ""))[:200]
                oc.log(level="info", result=oc.NO_ANOMALY, service_id=service_id, reason=entry["reason"],
                       model_id=answer["model_id"])
                continue

            invoke_writer(payload)
            counters["Findings"] += 1
            entry["outcome"] = "forwarded"

        summary["result"] = "OK"
        return summary
    finally:
        summary["duration_ms"] = int((time.time() - run_started) * 1000)
        oc.emf(METRIC_NAMESPACE, _DIMENSIONS, counters)
        oc.log(level="info", msg="run complete", **{k: v for k, v in summary.items() if k != "services"},
               services=summary.get("services"))
