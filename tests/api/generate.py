#!/usr/bin/env python3
"""
Generate the two files that only depend on what stacks/30-app deploys:

  environments/<env>.postman_environment.json   one host-<app> per app, read
                                                from stacks/30-app/envs/*.tfvars
  collections/health.postman_collection.json    GET <health_check_path> per app,
                                                asserting the app's own matcher

Both are committed so a reviewer can read what runs, and regenerated here so
they cannot drift from the tfvars: `--check` fails when the files on disk are
not what the tfvars produce, and `make api-check` runs it.

An app appears the moment its tfvars file exists; there is no second list to
keep in step. Identity and token variables are listed in the environment with
empty values so Postman users see the contract; the runner fills them from the
process environment (tests/api/run.sh) and never writes them to disk.

  python3 tests/api/generate.py            # write both files
  python3 tests/api/generate.py --check    # exit 1 if either is stale
"""

import argparse
import json
import re
import sys
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
APP_ENVS = REPO / "stacks" / "30-app" / "envs"
SCHEMA = "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"

DEFAULT_HEALTH_PATH = "/"
DEFAULT_MATCHER = "200-399"

# Variables every collection may reference. Empty here on purpose: run.sh passes
# the real values with --env-var, from the process environment or the CI secret.
RUNTIME_VARIABLES = [
    ("ci_header_name", "default", "Header the Cloudflare WAF rule skips the challenge for (optional)"),
    ("ci_header_value", "secret", "Its value"),
    ("qa_phone", "secret", "QA test identity for auth-qa: phone"),
    ("qa_pin", "secret", "QA test identity for auth-qa: pin"),
    ("qa_firebase_id", "secret", "QA test identity for auth-qa: firebase_id"),
    ("qa_firebase_cm", "secret", "Defaults to qa_firebase_id when empty"),
    ("qa_device_id", "default", "Sent as the deviceid header on sign-in"),
    ("qa_events_email", "secret", "QA test identity for eventos-qa: email"),
    ("qa_events_password", "secret", "QA test identity for eventos-qa: password"),
    ("token-app", "secret", "Set at run time by the auth sign-in request"),
    ("token-event", "secret", "Set at run time by the eventos login request"),
]

# Applies to every request of every generated collection.
COLLECTION_PREREQUEST = [
    "// Cloudflare challenges non-browser clients on every QA hostname. The WAF",
    "// rule that lets CI through keys on a header; when the runner provides it,",
    "// add it to every request.",
    "const ciHeader = pm.environment.get('ci_header_name');",
    "const ciValue = pm.environment.get('ci_header_value');",
    "if (ciHeader && ciValue) {",
    "    pm.request.headers.upsert({ key: ciHeader, value: ciValue });",
    "}",
]

COLLECTION_TEST = [
    "// A challenge page is a 403 with this header. Naming it separately keeps a",
    "// WAF misconfiguration from reading like an application failure.",
    "pm.test('not blocked by the Cloudflare challenge', function () {",
    "    pm.expect(pm.response.headers.get('cf-mitigated') || '', 'cf-mitigated header')",
    "        .to.not.equal('challenge');",
    "});",
]


def stable_id(name: str) -> str:
    return str(uuid.uuid5(uuid.NAMESPACE_URL, f"urbani-api-tests/{name}"))


def read_apps():
    """One record per committed app tfvars: slug, hostname, health path, matcher."""
    apps = []
    for path in sorted(APP_ENVS.glob("*.tfvars")):
        text = path.read_text()
        app = _scalar(text, "app")
        host = _first_list_item(text, "host_headers")
        if not app or not host:
            print(f"warning: {path.name}: no app or host_headers, skipped", file=sys.stderr)
            continue
        apps.append(
            {
                "app": app,
                "host": host,
                "health_path": _scalar(text, "health_check_path") or DEFAULT_HEALTH_PATH,
                "matcher": _scalar(text, "health_check_matcher") or DEFAULT_MATCHER,
                "source": path.name,
            }
        )
    return apps


def _scalar(text: str, key: str):
    m = re.search(rf'^\s*{re.escape(key)}\s*=\s*"([^"]*)"', text, re.M)
    return m.group(1) if m else None


def _first_list_item(text: str, key: str):
    m = re.search(rf'^\s*{re.escape(key)}\s*=\s*\[\s*"([^"]+)"', text, re.M)
    return m.group(1) if m else None


def matcher_ranges(matcher: str):
    """'200-399' -> [[200,399]]; '200,204' -> [[200,200],[204,204]]."""
    ranges = []
    for part in matcher.split(","):
        part = part.strip()
        if not part:
            continue
        if "-" in part:
            lo, hi = part.split("-", 1)
            ranges.append([int(lo), int(hi)])
        else:
            ranges.append([int(part), int(part)])
    return ranges or [[200, 399]]


def script(listen: str, lines):
    return {"listen": listen, "script": {"type": "text/javascript", "exec": list(lines)}}


def environment(env_name: str, apps):
    values = [
        {
            "key": f"host-{a['app']}",
            "value": f"https://{a['host']}",
            "type": "default",
            "enabled": True,
        }
        for a in apps
    ]
    values += [
        {"key": key, "value": "", "type": kind, "enabled": True}
        for key, kind, _ in RUNTIME_VARIABLES
    ]
    return {
        "id": stable_id(f"environment/{env_name}"),
        "name": f"urbani-{env_name}",
        "values": values,
        "_postman_variable_scope": "environment",
    }


def health_collection(apps):
    items = []
    for a in apps:
        ranges = matcher_ranges(a["matcher"])
        test = [
            "pm.test('request reached the host', function () {",
            "    pm.expect(pm.response.code, 'no response: hostname did not resolve or the connection failed').to.be.a('number');",
            "});",
            "if (typeof pm.response.code === 'number') {",
            f"    const ranges = {json.dumps(ranges)};",
            f"    pm.test('status matches {a['matcher']}', function () {{",
            "        const code = pm.response.code;",
            "        pm.expect(ranges.some(([lo, hi]) => code >= lo && code <= hi),",
            f"            'status ' + code + ' for {a['app']} {a['health_path']}').to.be.true;",
            "    });",
            "    pm.test('answers within 10s', function () {",
            "        pm.expect(pm.response.responseTime).to.be.below(10000);",
            "    });",
            "}",
        ]
        path_parts = [p for p in a["health_path"].split("/") if p]
        items.append(
            {
                "name": a["app"],
                "description": f"host_headers[0] and health_check_path from stacks/30-app/envs/{a['source']}",
                "item": [
                    {
                        "name": f"GET {a['health_path']}",
                        "event": [script("test", test)],
                        "request": {
                            "method": "GET",
                            "header": [],
                            "url": {
                                "raw": f"{{{{host-{a['app']}}}}}{a['health_path']}",
                                "host": [f"{{{{host-{a['app']}}}}}"],
                                "path": path_parts,
                            },
                        },
                        "response": [],
                    }
                ],
            }
        )
    return {
        "info": {
            "_postman_id": stable_id("collection/health"),
            "name": "urbani health",
            "description": (
                "One request per deployed app: the path its ALB target group probes, "
                "through the public QA hostname. Generated by tests/api/generate.py "
                "from stacks/30-app/envs/*.tfvars; do not edit by hand."
            ),
            "schema": SCHEMA,
        },
        "event": [script("prerequest", COLLECTION_PREREQUEST), script("test", COLLECTION_TEST)],
        "item": items,
        "variable": [],
    }


def render(obj) -> str:
    return json.dumps(obj, indent=2, ensure_ascii=False) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--env", default="qa", help="environment name (default: qa)")
    parser.add_argument("--check", action="store_true", help="fail if the files on disk are stale")
    args = parser.parse_args()

    apps = read_apps()
    if not apps:
        print(f"no app tfvars found under {APP_ENVS}", file=sys.stderr)
        return 1

    outputs = {
        HERE / "environments" / f"{args.env}.postman_environment.json": render(environment(args.env, apps)),
        HERE / "collections" / "health.postman_collection.json": render(health_collection(apps)),
    }

    if args.check:
        stale = [p for p, content in outputs.items() if not p.exists() or p.read_text() != content]
        if stale:
            for p in stale:
                print(f"stale: {p.relative_to(REPO)}")
            print("regenerate with: python3 tests/api/generate.py")
            return 1
        print(f"tests/api: environment and health collection match {len(apps)} app tfvars")
        return 0

    for p, content in outputs.items():
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content)
        print(f"wrote {p.relative_to(REPO)}")
    print("apps: " + ", ".join(a["app"] for a in apps))
    return 0


if __name__ == "__main__":
    sys.exit(main())
