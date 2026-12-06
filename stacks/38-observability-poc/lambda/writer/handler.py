"""UrbaniAlertWriterFn (proposal step 6).

The only function that writes to the alerts table. It receives one payload
per analysed service from the collector and either:

  - "finding": parses the model's answer, validates it against the
    UrbaniIncidentAlert contract (every reason reported at once), drops any
    evidence line that is not in the collected window, and stores the alert;
    a NO_ANOMALY_DETECTED answer or a contract failure stores nothing and is
    recorded in the function's log and metrics instead;
  - "recurrence": bumps the occurrence counter of an existing alert whose
    fingerprint the collector saw again within the cooldown.

A contract failure returns normally, so Lambda does not retry what cannot
succeed. A storage failure raises, so the asynchronous invocation is retried
and finally parked in the dead-letter queue.
"""

from __future__ import annotations

import os
import time
import uuid
from decimal import Decimal

import boto3
from botocore.exceptions import ClientError

import obs_common as oc

TABLE_NAME = os.environ["TABLE_NAME"]
ALERT_TTL_DAYS = int(os.environ.get("ALERT_TTL_DAYS", "0") or "0")
METRIC_NAMESPACE = os.environ.get("METRIC_NAMESPACE", "UrbaniObservabilityPOC")
FUNCTION_NAME = os.environ.get("AWS_LAMBDA_FUNCTION_NAME", "writer")

_DIMENSIONS = {"Function": "writer"}

table = boto3.resource("dynamodb").Table(TABLE_NAME)


def to_dynamo(value):
    """DynamoDB refuses floats and empty sets; make the item storable."""
    if isinstance(value, bool) or value is None:
        return value
    if isinstance(value, float):
        return Decimal(str(round(value, 6)))
    if isinstance(value, dict):
        return {str(k): to_dynamo(v) for k, v in value.items() if v is not None}
    if isinstance(value, (list, tuple)):
        return [to_dynamo(v) for v in value]
    return value


def handle_finding(event: dict) -> dict:
    service_id = str(event.get("service_id") or "unknown")
    grounding = None if event.get("grounding") == "skip" else list(event.get("lines") or [])
    try:
        parsed = oc.extract_json(event.get("model_output"))
        alert = oc.validate_alert(parsed, grounding)
    except oc.ContractError as e:
        oc.log(level="warning", result="REJECTED", service_id=service_id, reasons=e.reasons,
               model_id=event.get("model_id"), model_output_head=str(event.get("model_output"))[:500])
        oc.emf(METRIC_NAMESPACE, _DIMENSIONS, {"RejectedFindings": 1, "AlertsWritten": 0})
        return {"result": "REJECTED", "service_id": service_id, "reasons": e.reasons}

    if alert is None:
        oc.log(level="info", result=oc.NO_ANOMALY, service_id=service_id, model_id=event.get("model_id"))
        oc.emf(METRIC_NAMESPACE, _DIMENSIONS, {"NoAnomaly": 1, "AlertsWritten": 0})
        return {"result": oc.NO_ANOMALY, "service_id": service_id}

    now = oc.utc_now_iso()
    window = event.get("window") or {}
    timestamp = window.get("end") or now
    item = {
        # Table keys and the GSI key, snake_case as in the table design.
        "service_id": service_id,
        "timestamp": timestamp,
        "anomaly_type": alert["anomaly_type"],
        # UrbaniIncidentAlert body, camelCase as in the proposal's contract.
        "alertId": str(uuid.uuid4()),
        "severity": alert["severity"],
        "summary": alert["summary"],
        "probableCause": alert["probableCause"],
        "evidence": alert["evidence"],
        "recommendedActions": alert["recommendedActions"],
        "confidence": alert["confidence"],
        "modelId": event.get("model_id"),
        "recurring": alert["recurring"],
        # Provenance and pattern memory.
        "fingerprint": event.get("fingerprint"),
        "log_group": event.get("log_group"),
        "window_start": window.get("start"),
        "window_end": window.get("end"),
        "line_count": int(event.get("line_count") or 0),
        "occurrences": 1,
        "first_seen": now,
        "last_seen": now,
        "requested_model_id": event.get("requested_model_id"),
        "fallback_used": bool(event.get("fallback_used")),
        "guardrail": event.get("guardrail"),
        "usage": event.get("usage"),
        "latency_ms": int(event.get("latency_ms") or 0),
        "previous_alert": event.get("previous_alert"),
        "ungrounded_evidence_dropped": alert["ungroundedEvidenceDropped"],
        "collector_request_id": event.get("collector_request_id"),
        "schema_version": oc.SCHEMA_VERSION,
        "created_by": FUNCTION_NAME,
    }
    if ALERT_TTL_DAYS > 0:
        item["expires_at"] = int(time.time()) + ALERT_TTL_DAYS * 86400

    try:
        table.put_item(
            Item=to_dynamo(item),
            ConditionExpression="attribute_not_exists(service_id) AND attribute_not_exists(#ts)",
            ExpressionAttributeNames={"#ts": "timestamp"},
        )
    except ClientError as e:
        if e.response.get("Error", {}).get("Code") == "ConditionalCheckFailedException":
            oc.log(level="info", result="DUPLICATE", service_id=service_id, timestamp=timestamp)
            return {"result": "DUPLICATE", "service_id": service_id, "timestamp": timestamp}
        raise

    oc.log(level="info", result="WRITTEN", service_id=service_id, timestamp=timestamp, alertId=item["alertId"],
           anomaly_type=item["anomaly_type"], severity=item["severity"], confidence=item["confidence"],
           evidence_lines=len(item["evidence"]), dropped=item["ungrounded_evidence_dropped"],
           model_id=item["modelId"], summary=item["summary"])
    oc.emf(METRIC_NAMESPACE, _DIMENSIONS, {"AlertsWritten": 1, "RejectedFindings": 0})
    oc.emf(METRIC_NAMESPACE, {"Function": "writer", "Severity": item["severity"]}, {"AlertsBySeverity": 1})
    return {"result": "WRITTEN", "service_id": service_id, "timestamp": timestamp, "alertId": item["alertId"]}


def handle_recurrence(event: dict) -> dict:
    key = {"service_id": str(event.get("service_id")), "timestamp": str(event.get("timestamp"))}
    try:
        table.update_item(
            Key=key,
            UpdateExpression="ADD occurrences :one SET last_seen = :now, last_line_count = :n",
            ConditionExpression="attribute_exists(service_id)",
            ExpressionAttributeValues={
                ":one": 1,
                ":now": event.get("seen_at") or oc.utc_now_iso(),
                ":n": int(event.get("line_count") or 0),
            },
        )
    except ClientError as e:
        if e.response.get("Error", {}).get("Code") == "ConditionalCheckFailedException":
            oc.log(level="warning", result="MISSING", msg="recurrence for an alert that no longer exists", **key)
            return {"result": "MISSING", **key}
        raise
    oc.log(level="info", result="RECURRENCE", **key, line_count=event.get("line_count"))
    oc.emf(METRIC_NAMESPACE, _DIMENSIONS, {"Recurrences": 1})
    return {"result": "RECURRENCE", **key}


def lambda_handler(event, context):
    kind = (event or {}).get("kind")
    if kind == "finding":
        return handle_finding(event)
    if kind == "recurrence":
        return handle_recurrence(event)
    oc.log(level="warning", result="IGNORED", msg="unknown payload kind", kind=kind)
    return {"result": "IGNORED", "kind": kind}
