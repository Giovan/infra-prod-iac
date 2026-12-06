"""The read-only API behind API Gateway (proposal step 8's data source).

Three GET routes, all behind an API key, all read-only, all labelled with
their provenance so the dashboard can say whether a value is live:

  /logs/latest     the application log lines of the last N minutes
  /alerts/latest   the alerts the writer stored, newest first
  /services        the services the collector watches, from the log groups

Nothing here is cached beyond one warm container, and nothing is written.
"""

from __future__ import annotations

import json
import os
import re
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timedelta, timezone
from decimal import Decimal

import boto3
from boto3.dynamodb.conditions import Attr, Key
from botocore.exceptions import ClientError

import obs_common as oc


def _env(name, default=None):
    v = os.environ.get(name)
    return v if v not in (None, "") else default


LOG_GROUP_PREFIX = _env("LOG_GROUP_PREFIX", "")
LOG_GROUP_SUFFIX = _env("LOG_GROUP_SUFFIX", "")
LOG_GROUPS = [g for g in (_env("LOG_GROUPS", "") or "").split(",") if g]
TABLE_NAME = _env("TABLE_NAME")
REGION = _env("AWS_REGION", "us-east-2")
DEFAULT_MINUTES = int(_env("DEFAULT_MINUTES", "5"))
MAX_MINUTES = int(_env("MAX_MINUTES", "60"))
MAX_EVENTS = int(_env("MAX_EVENTS", "1000"))
MAX_PAGES_PER_GROUP = int(_env("MAX_PAGES_PER_GROUP", "5"))
MAX_ALERT_HOURS = int(_env("MAX_ALERT_HOURS", "720"))
METRIC_NAMESPACE = _env("METRIC_NAMESPACE", "UrbaniObservabilityPOC")

logs = boto3.client("logs")
table = boto3.resource("dynamodb").Table(TABLE_NAME) if TABLE_NAME else None

_group_cache = {"at": 0.0, "groups": []}


class BadRequest(Exception):
    def __init__(self, message, status=400, **extra):
        super().__init__(message)
        self.status = status
        self.body = {"error": message, **extra}


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def _json_default(o):
    if isinstance(o, Decimal):
        return int(o) if o == o.to_integral_value() else float(o)
    if isinstance(o, datetime):
        return oc.to_iso(o)
    return str(o)


def respond(status: int, body: dict) -> dict:
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json", "Cache-Control": "no-store"},
        "body": json.dumps(body, default=_json_default),
    }


def _int_param(params: dict, name: str, default: int, low: int, high: int) -> int:
    raw = params.get(name)
    if raw in (None, ""):
        return default
    try:
        value = int(raw)
    except ValueError:
        raise BadRequest(f"{name} must be an integer between {low} and {high}")
    if not low <= value <= high:
        raise BadRequest(f"{name} must be between {low} and {high}")
    return value


def discover_log_groups() -> list[dict]:
    if time.time() - _group_cache["at"] < 300 and _group_cache["groups"]:
        return _group_cache["groups"]
    found = []
    if LOG_GROUPS:
        for name in LOG_GROUPS:
            found.append({"service_id": oc.service_id_from_log_group(name, LOG_GROUP_PREFIX, LOG_GROUP_SUFFIX),
                          "log_group": name})
    else:
        paginator = logs.get_paginator("describe_log_groups")
        kwargs = {"logGroupNamePrefix": LOG_GROUP_PREFIX} if LOG_GROUP_PREFIX else {}
        for page in paginator.paginate(**kwargs):
            for g in page.get("logGroups", []):
                name = g["logGroupName"]
                if LOG_GROUP_SUFFIX and not name.endswith(LOG_GROUP_SUFFIX):
                    continue
                found.append({
                    "service_id": oc.service_id_from_log_group(name, LOG_GROUP_PREFIX, LOG_GROUP_SUFFIX),
                    "log_group": name,
                    "retention_days": g.get("retentionInDays"),
                    "stored_bytes": g.get("storedBytes"),
                })
    found.sort(key=lambda s: s["service_id"])
    _group_cache.update(at=time.time(), groups=found)
    return found


def _pick_services(params: dict) -> list[dict]:
    services = discover_log_groups()
    wanted = (params.get("service") or "").strip()
    if not wanted:
        return services
    names = {w.strip() for w in wanted.split(",") if w.strip()}
    chosen = [s for s in services if s["service_id"] in names]
    unknown = sorted(names - {s["service_id"] for s in chosen})
    if unknown:
        raise BadRequest("unknown service", status=404, unknown=unknown,
                         services=[s["service_id"] for s in services])
    return chosen


# ---------------------------------------------------------------------------
# Routes
# ---------------------------------------------------------------------------

def _filter_group(service: dict, start_ms: int, end_ms: int, pattern: str | None, deadline: float):
    events, pages, truncated = [], 0, False
    kwargs = {"logGroupName": service["log_group"], "startTime": start_ms, "endTime": end_ms, "limit": 1000}
    if pattern:
        kwargs["filterPattern"] = pattern
    while True:
        page = logs.filter_log_events(**kwargs)
        pages += 1
        for e in page.get("events", []):
            events.append({
                "timestamp": oc.to_iso(datetime.fromtimestamp(e["timestamp"] / 1000, tz=timezone.utc)),
                "service_id": service["service_id"],
                "log_group": service["log_group"],
                "log_stream": e.get("logStreamName"),
                "message": (e.get("message") or "").rstrip(),
            })
        token = page.get("nextToken")
        if not token:
            break
        if pages >= MAX_PAGES_PER_GROUP or time.time() > deadline:
            truncated = True
            break
        kwargs["nextToken"] = token
    return events, truncated


def logs_latest(params: dict, deadline: float) -> dict:
    minutes = _int_param(params, "minutes", DEFAULT_MINUTES, 1, MAX_MINUTES)
    limit = _int_param(params, "limit", min(200, MAX_EVENTS), 1, MAX_EVENTS)
    term = (params.get("filter") or "").strip()
    if len(term) > 100:
        raise BadRequest("filter is limited to 100 characters")
    # A plain term, matched case-insensitively; the %...% form is CloudWatch's regex syntax.
    pattern = f"%(?i){re.escape(term)}%" if term else None

    end = datetime.now(timezone.utc)
    start = end - timedelta(minutes=minutes)
    services = _pick_services(params)

    events, truncated, per_service = [], False, {}
    with ThreadPoolExecutor(max_workers=8) as pool:
        futures = {pool.submit(_filter_group, s, int(start.timestamp() * 1000), int(end.timestamp() * 1000),
                               pattern, deadline): s for s in services}
        for fut in as_completed(futures):
            s = futures[fut]
            try:
                got, cut = fut.result()
            except ClientError as e:
                oc.log(level="warning", msg="filter_log_events failed", log_group=s["log_group"],
                       error=e.response.get("Error", {}).get("Code"))
                per_service[s["service_id"]] = {"log_group": s["log_group"], "events": 0, "error": "unavailable"}
                continue
            events.extend(got)
            truncated = truncated or cut
            per_service[s["service_id"]] = {"log_group": s["log_group"], "events": len(got), "truncated": cut}

    events.sort(key=lambda e: e["timestamp"], reverse=True)
    if len(events) > limit:
        truncated = True
        events = events[:limit]
    return {
        "provenance": "live",
        "source": "cloudwatch-logs",
        "region": REGION,
        "generated_at": oc.utc_now_iso(),
        "window": {"start": oc.to_iso(start), "end": oc.to_iso(end), "minutes": minutes},
        "filter": term or None,
        "services": [{"service_id": k, **v} for k, v in sorted(per_service.items())],
        "events": events,
        "count": len(events),
        "truncated": truncated,
    }


def alerts_latest(params: dict, deadline: float) -> dict:
    if table is None:
        raise BadRequest("alerts table not configured", status=503)
    hours = _int_param(params, "hours", 24, 1, MAX_ALERT_HOURS)
    limit = _int_param(params, "limit", 50, 1, 200)
    since = oc.to_iso(datetime.now(timezone.utc) - timedelta(hours=hours))
    service = (params.get("service") or "").strip()
    anomaly_type = (params.get("anomaly_type") or "").strip().upper()

    items = []
    if service:
        resp = table.query(KeyConditionExpression=Key("service_id").eq(service) & Key("timestamp").gte(since),
                           ScanIndexForward=False, Limit=limit)
        items = resp.get("Items", [])
    elif anomaly_type:
        resp = table.query(IndexName="anomaly_type-index",
                           KeyConditionExpression=Key("anomaly_type").eq(anomaly_type) & Key("timestamp").gte(since),
                           ScanIndexForward=False, Limit=limit)
        items = resp.get("Items", [])
    else:
        # The table is small in this proof of concept; a bounded scan is enough.
        kwargs = {"FilterExpression": Attr("timestamp").gte(since)}
        scanned = 0
        while True:
            resp = table.scan(**kwargs)
            items.extend(resp.get("Items", []))
            scanned += resp.get("ScannedCount", 0)
            key = resp.get("LastEvaluatedKey")
            if not key or scanned >= 5000 or time.time() > deadline:
                break
            kwargs["ExclusiveStartKey"] = key
        items.sort(key=lambda i: i.get("timestamp", ""), reverse=True)
        items = items[:limit]

    return {
        "provenance": "live",
        "source": "dynamodb",
        "table": TABLE_NAME,
        "generated_at": oc.utc_now_iso(),
        "since": since,
        "filter": {"service": service or None, "anomaly_type": anomaly_type or None},
        "alerts": items,
        "count": len(items),
    }


def services(params: dict, deadline: float) -> dict:
    found = discover_log_groups()

    def last_event(s):
        try:
            streams = logs.describe_log_streams(logGroupName=s["log_group"], orderBy="LastEventTime",
                                                descending=True, limit=1).get("logStreams", [])
        except ClientError:
            return s["service_id"], None
        ts = streams[0].get("lastEventTimestamp") if streams else None
        return s["service_id"], (oc.to_iso(datetime.fromtimestamp(ts / 1000, tz=timezone.utc)) if ts else None)

    last = {}
    with ThreadPoolExecutor(max_workers=8) as pool:
        for fut in as_completed([pool.submit(last_event, s) for s in found]):
            sid, ts = fut.result()
            last[sid] = ts

    return {
        "provenance": "live",
        "source": "cloudwatch-logs",
        "region": REGION,
        "generated_at": oc.utc_now_iso(),
        "services": [{**s, "last_event_at": last.get(s["service_id"])} for s in found],
        "count": len(found),
    }


ROUTES = {
    "logs/latest": logs_latest,
    "alerts/latest": alerts_latest,
    "services": services,
}


def lambda_handler(event, context):
    started = time.time()
    remaining = context.get_remaining_time_in_millis() / 1000.0 if context else 25.0
    deadline = started + max(5.0, remaining - 5.0)
    path = (event.get("pathParameters") or {}).get("proxy") or (event.get("path") or "").strip("/")
    path = path.strip("/")
    params = event.get("queryStringParameters") or {}
    identity = (event.get("requestContext") or {}).get("identity") or {}
    request = {"route": path, "params": params, "api_key_id": identity.get("apiKeyId"),
               "source_ip": identity.get("sourceIp"), "request_id": (event.get("requestContext") or {}).get("requestId")}

    if (event.get("httpMethod") or "GET").upper() != "GET":
        return respond(405, {"error": "read-only API: GET only"})
    handler = ROUTES.get(path)
    if handler is None:
        return respond(404, {"error": "unknown route", "routes": sorted(ROUTES)})
    try:
        body = handler(params, deadline)
        status = 200
    except BadRequest as e:
        body, status = e.body, e.status
    except Exception as e:  # noqa: BLE001 - the detail goes to the log, never to the client
        oc.log(level="error", msg="request failed", error=repr(e)[:500], **request)
        body, status = {"error": "internal error", "request_id": request["request_id"]}, 500
    duration_ms = int((time.time() - started) * 1000)
    oc.log(level="info", status=status, duration_ms=duration_ms, count=body.get("count"), **request)
    oc.emf(METRIC_NAMESPACE, {"Function": "api", "Route": path or "unknown"},
           {"Requests": 1, "Errors": 1 if status >= 500 else 0, "DurationMs": duration_ms},
           units={"DurationMs": "Milliseconds"})
    return respond(status, body)
