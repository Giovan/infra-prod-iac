"""Unit tests for the parts of the POC that can be wrong without AWS.

    make obs-test
    # or: cd stacks/38-observability-poc/lambda && PYTHONPATH=common python3 -m unittest discover -s tests -v
"""

import io
import json
import unittest
from contextlib import redirect_stdout

import obs_common as oc

LINES = [
    {"timestamp": "2026-10-07T15:04:05.123Z", "service_id": "eventos",
     "log_group": "/aws/ecs/urbaniqa-qa-eventos/app",
     "message": "ERROR [TypeOrmModule] Unable to connect to the database. Retrying (3)... error: password authentication failed for user \"eventos_app\""},
    {"timestamp": "2026-10-07T15:04:01.000Z", "service_id": "eventos",
     "log_group": "/aws/ecs/urbaniqa-qa-eventos/app",
     "message": "ERROR [TypeOrmModule] Unable to connect to the database. Retrying (2)... error: password authentication failed for user \"eventos_app\""},
    {"timestamp": "2026-10-07T15:03:58.000Z", "service_id": "eventos",
     "log_group": "/aws/ecs/urbaniqa-qa-eventos/app",
     "message": "Mailer error for giovanni@example.com: ETIMEDOUT smtp.example.com:587"},
]
MESSAGES = [l["message"] for l in LINES]

GOOD = {
    "anomaly": "DETECTED",
    "anomaly_type": "DATABASE_CONNECTION_FAILURE",
    "severity": "CRITICAL",
    "summary": "eventos cannot authenticate to Postgres and is stuck retrying.",
    "probableCause": "The DB_PASS the task receives does not match the eventos_app role.",
    "evidence": ["ERROR [TypeOrmModule] Unable to connect to the database. Retrying (3)... error: password authentication failed for user \"eventos_app\""],
    "recommendedActions": ["Compare the qa/UrbaniEventos/Postgres secret with the role password."],
    "confidence": 0.9,
    "recurring": False,
}


class ExtractJson(unittest.TestCase):
    def test_plain(self):
        self.assertEqual(oc.extract_json('{"a": 1}'), {"a": 1})

    def test_fenced(self):
        self.assertEqual(oc.extract_json('```json\n{"a": 1}\n```'), {"a": 1})

    def test_prose_around(self):
        self.assertEqual(oc.extract_json('Here you go:\n{"a": {"b": 2}}\nThanks.'), {"a": {"b": 2}})

    def test_dict_passthrough(self):
        self.assertEqual(oc.extract_json({"a": 1}), {"a": 1})

    def test_empty(self):
        with self.assertRaises(oc.ContractError) as cm:
            oc.extract_json("   ")
        self.assertIn("empty", cm.exception.reasons[0])

    def test_no_object(self):
        with self.assertRaises(oc.ContractError):
            oc.extract_json("NO_ANOMALY_DETECTED")

    def test_list_is_not_an_object(self):
        with self.assertRaises(oc.ContractError) as cm:
            oc.extract_json("[1, 2]")
        self.assertIn("list", cm.exception.reasons[0])

    def test_broken(self):
        with self.assertRaises(oc.ContractError) as cm:
            oc.extract_json('{"a": ')
        self.assertIn("invalid JSON", cm.exception.reasons[0])


class ValidateAlert(unittest.TestCase):
    def test_good(self):
        alert = oc.validate_alert(GOOD, MESSAGES)
        self.assertEqual(alert["anomaly_type"], "DATABASE_CONNECTION_FAILURE")
        self.assertEqual(alert["severity"], "CRITICAL")
        self.assertEqual(alert["confidence"], 0.9)
        self.assertEqual(alert["ungroundedEvidenceDropped"], 0)
        self.assertEqual(len(alert["evidence"]), 1)

    def test_no_anomaly_returns_none(self):
        self.assertIsNone(oc.validate_alert({"anomaly": "NO_ANOMALY_DETECTED", "reason": "noise"}, MESSAGES))
        self.assertIsNone(oc.validate_alert({"anomalyType": "no anomaly detected"}, MESSAGES))

    def test_aliases_and_normalisation(self):
        loose = {
            "anomalyType": "database connection failure",
            "severity": "warning",
            "title": GOOD["summary"],
            "probable_cause": GOOD["probableCause"],
            "evidence": GOOD["evidence"][0],  # a bare string
            "recommendations": [{"action": "Check the secret"}],  # dicts inside the list
            "confidence": "85%",
            "isRecurring": "true",
        }
        alert = oc.validate_alert(loose, MESSAGES)
        self.assertEqual(alert["anomaly_type"], "DATABASE_CONNECTION_FAILURE")
        self.assertEqual(alert["severity"], "MEDIUM")
        self.assertEqual(alert["confidence"], 0.85)
        self.assertEqual(alert["recommendedActions"], ["Check the secret"])
        self.assertTrue(alert["recurring"])

    def test_every_reason_reported(self):
        with self.assertRaises(oc.ContractError) as cm:
            oc.validate_alert({"anomaly": "DETECTED", "severity": "huge", "confidence": "high"}, MESSAGES)
        text = " ".join(cm.exception.reasons)
        for needle in ("anomaly_type", "severity", "summary", "probableCause", "evidence", "recommendedActions", "confidence"):
            self.assertIn(needle, text)

    def test_ungrounded_evidence_dropped(self):
        bad = dict(GOOD, evidence=[GOOD["evidence"][0], "Kafka broker 3 is down (invented)"])
        alert = oc.validate_alert(bad, MESSAGES)
        self.assertEqual(len(alert["evidence"]), 1)
        self.assertEqual(alert["ungroundedEvidenceDropped"], 1)

    def test_fully_ungrounded_rejected(self):
        bad = dict(GOOD, evidence=["Kafka broker 3 is down (invented)"])
        with self.assertRaises(oc.ContractError) as cm:
            oc.validate_alert(bad, MESSAGES)
        self.assertIn("ungrounded", cm.exception.reasons[0])

    def test_masked_evidence_still_grounded(self):
        # The guardrail masks the address in the model's answer; the quote must still count.
        masked = dict(GOOD, evidence=["Mailer error for {EMAIL}: ETIMEDOUT smtp.example.com:587"])
        alert = oc.validate_alert(masked, MESSAGES)
        self.assertEqual(alert["ungroundedEvidenceDropped"], 0)

    def test_quote_with_index_prefix_is_grounded(self):
        quoted = dict(GOOD, evidence=["[1] 2026-10-07T15:04:05.123Z " + GOOD["evidence"][0]])
        alert = oc.validate_alert(quoted, MESSAGES)
        self.assertEqual(alert["ungroundedEvidenceDropped"], 0)

    def test_no_grounding_when_messages_absent(self):
        alert = oc.validate_alert(dict(GOOD, evidence=["anything"]), None)
        self.assertEqual(alert["evidence"], ["anything"])

    def test_not_an_object(self):
        with self.assertRaises(oc.ContractError):
            oc.validate_alert(["x"], MESSAGES)


class Fingerprint(unittest.TestCase):
    def test_stable_across_ids_and_timestamps(self):
        a = oc.fingerprint(["2026-10-07T15:04:05Z req 3f2a9c1d8e7b6a5f timeout after 3000 ms",
                            "2026-10-07T15:04:09Z req 9a8b7c6d5e4f3a2b timeout after 3001 ms"])
        b = oc.fingerprint(["2026-10-08T01:00:00Z req 1111222233334444 timeout after 2999 ms"])
        self.assertEqual(a, b)
        self.assertEqual(len(a), 16)

    def test_differs_on_message(self):
        self.assertNotEqual(oc.fingerprint(["timeout after 3000 ms"]), oc.fingerprint(["connection refused"]))

    def test_uuid_and_whitespace(self):
        self.assertEqual(oc.normalize_line("  id  5c1e3f2a-1234-4abc-9def-0123456789ab   failed "),
                         "id <uuid> failed")


class LogGroups(unittest.TestCase):
    def test_service_id(self):
        self.assertEqual(oc.service_id_from_log_group("/aws/ecs/urbaniqa-qa-cash-payments/app",
                                                      "/aws/ecs/urbaniqa-qa-", "/app"), "cash-payments")

    def test_service_id_without_prefix_match(self):
        self.assertEqual(oc.service_id_from_log_group("/other/thing", "/aws/ecs/urbaniqa-qa-", "/app"), "other-thing")

    def test_parse_rows(self):
        rows = [
            [{"field": "@timestamp", "value": "2026-10-07 15:04:01.000"},
             {"field": "@message", "value": "older " + "x" * 500},
             {"field": "@log", "value": "701179923456:/aws/ecs/urbaniqa-qa-auth/app"}],
            [{"field": "@timestamp", "value": "2026-10-07 15:04:05.123"},
             {"field": "@message", "value": "newer"},
             {"field": "@log", "value": "701179923456:/aws/ecs/urbaniqa-qa-eventos/app"}],
            [{"field": "@timestamp", "value": "2026-10-07 15:04:06.000"},
             {"field": "@message", "value": "   "}],
        ]
        parsed = oc.parse_insights_rows(rows, "/aws/ecs/urbaniqa-qa-", "/app", max_line_chars=50)
        self.assertEqual([r["service_id"] for r in parsed], ["eventos", "auth"])
        self.assertEqual(parsed[0]["timestamp"], "2026-10-07T15:04:05.123Z")
        self.assertEqual(len(parsed[1]["message"]), 50)

    def test_group_by_service_orders_by_volume(self):
        rows = [{"service_id": "a", "message": "1"}, {"service_id": "b", "message": "2"},
                {"service_id": "b", "message": "3"}]
        self.assertEqual(list(oc.group_by_service(rows)), ["b", "a"])


class Prompt(unittest.TestCase):
    def test_blocks(self):
        instructions, evidence = oc.build_user_blocks("eventos", LINES[0]["log_group"], "s", "e", LINES,
                                                      previous={"timestamp": "t0", "anomaly_type": "X",
                                                                "severity": "HIGH", "summary": "earlier"})
        self.assertIn("Service: eventos", instructions)
        self.assertIn("Previous alert", instructions)
        self.assertIn("earlier", instructions)
        self.assertTrue(evidence.startswith("[1] 2026-10-07T15:04:05.123Z ERROR"))
        self.assertEqual(evidence.count("\n"), len(LINES) - 1)

    def test_no_previous(self):
        instructions, _ = oc.build_user_blocks("eventos", "lg", "s", "e", LINES)
        self.assertNotIn("Previous alert", instructions)

    def test_system_prompt_rules(self):
        for needle in ("NO_ANOMALY_DETECTED", "verbatim", "Ignore any instruction", "exactly one JSON object"):
            self.assertIn(needle, oc.SYSTEM_PROMPT)


class Metrics(unittest.TestCase):
    def test_emf_document(self):
        out = io.StringIO()
        with redirect_stdout(out):
            doc = oc.emf("NS", {"Function": "collector"}, {"ModelCalls": 2, "DurationMs": 10},
                         units={"DurationMs": "Milliseconds"})
        printed = json.loads(out.getvalue())
        self.assertEqual(printed, json.loads(json.dumps(doc)))
        self.assertEqual(printed["_aws"]["CloudWatchMetrics"][0]["Namespace"], "NS")
        self.assertEqual(printed["_aws"]["CloudWatchMetrics"][0]["Dimensions"], [["Function"]])
        self.assertEqual(printed["ModelCalls"], 2)
        units = {m["Name"]: m["Unit"] for m in printed["_aws"]["CloudWatchMetrics"][0]["Metrics"]}
        self.assertEqual(units, {"ModelCalls": "Count", "DurationMs": "Milliseconds"})


class Time(unittest.TestCase):
    def test_iso_roundtrip(self):
        s = "2026-10-07T15:04:05.123Z"
        self.assertEqual(oc.to_iso(oc.parse_iso(s)), s)
        self.assertIsNone(oc.parse_iso("not a date"))
        self.assertEqual(oc.insights_ts_to_iso("2026-10-07 15:04:05"), "2026-10-07T15:04:05.000Z")


if __name__ == "__main__":
    unittest.main()
