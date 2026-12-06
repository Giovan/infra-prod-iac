#!/usr/bin/env python3
"""
Extract the QA-safe subset of the team's Postman export into two collections
that can run unattended:

  collections/public.postman_collection.json         reads that need no identity
  collections/authenticated.postman_collection.json  a sign-in, then reads with
                                                     the token it returned

The export itself (urbani.postman_collection.json, 257 requests) is not what
runs: it mixes localhost, dev, prod and QA hosts, carries live JWTs and test
phone numbers in bodies, and most of it moves money or sends SMS. Everything
that runs is listed in SELECTION below, by the URL it has in the export, so a
review of this file is a review of what CI does to QA.

What the curation changes on every selected request:

  host      -> {{host-<app>}}            the QA environment supplies it
  bearer    -> {{token-app}} / {{token-event}}   captured by the sign-in request
  bodies    -> rebuilt with {{qa_*}} variables, never copied from the export
  responses -> dropped (saved examples carry real data)
  tests     -> "status 2xx" on every request, plus any listed here

The export is read from the repository root (or --raw) and is deliberately not
committed. Re-run after each new export; the output is deterministic, so git
shows exactly what changed. A JWT or an e-mail address surviving into the
output fails the run.

  python3 tests/api/curate.py
  python3 tests/api/curate.py --raw ~/Downloads/urbani.postman_collection.json
"""

import argparse
import json
import re
import sys
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
SCHEMA = "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"

STATUS_2XX = [
    "pm.test('request reached the host', function () {",
    "    pm.expect(pm.response.code, 'no response: hostname did not resolve or the connection failed').to.be.a('number');",
    "});",
    "if (typeof pm.response.code === 'number') {",
    "    pm.test('status 2xx', function () {",
    "        pm.expect(pm.response.code, 'status ' + pm.response.code).to.be.within(200, 299);",
    "    });",
    "}",
]

SIGN_IN_PRE = [
    "// firebase_cm is a second registration token; QA needs no distinct one.",
    "if (!pm.environment.get('qa_firebase_cm')) {",
    "    pm.variables.set('qa_firebase_cm', pm.environment.get('qa_firebase_id'));",
    "}",
    "if (!pm.environment.get('qa_device_id')) {",
    "    pm.variables.set('qa_device_id', 'ci-newman');",
    "}",
]

SIGN_IN_TEST = STATUS_2XX + [
    "const body = pm.response.json();",
    "pm.test('sign-in returned user_token', function () {",
    "    pm.expect(body.user_token, 'user_token').to.be.a('string').that.is.not.empty;",
    "});",
    "if (body.user_token) {",
    "    pm.environment.set('token-app', body.user_token);",
    "}",
]

EVENTS_LOGIN_TEST = STATUS_2XX + [
    "const body = pm.response.json();",
    "pm.test('login returned access_token', function () {",
    "    pm.expect(body.access_token, 'access_token').to.be.a('string').that.is.not.empty;",
    "});",
    "if (body.access_token) {",
    "    pm.environment.set('token-event', body.access_token);",
    "}",
]

# Same two scripts generate.py puts on the health collection.
COLLECTION_PREREQUEST = [
    "const ciHeader = pm.environment.get('ci_header_name');",
    "const ciValue = pm.environment.get('ci_header_value');",
    "if (ciHeader && ciValue) {",
    "    pm.request.headers.upsert({ key: ciHeader, value: ciValue });",
    "}",
]

COLLECTION_TEST = [
    "pm.test('not blocked by the Cloudflare challenge', function () {",
    "    pm.expect(pm.response.headers.get('cf-mitigated') || '', 'cf-mitigated header')",
    "        .to.not.equal('challenge');",
    "});",
]

JSON_HEADER = ("Content-Type", "application/json")

# ---------------------------------------------------------------------------
# What runs. One entry per request, keyed by how the export spells it:
#   (method, host token as written in the export, path without query).
# Folder order below is run order; a sign-in must precede what uses its token.
# ---------------------------------------------------------------------------
SELECTION = {
    "public": [
        {
            "app": "static-cdd",
            "description": "Catalog reads that need no identity.",
            "requests": [
                {"key": ("GET", "{{urbani-static-cdd-qa}}", "/api/v1/configs/cities/MTY"), "name": "configs cities MTY", "auth": None},
            ],
        },
        {
            "app": "static",
            "description": "Public configuration and rates.",
            "requests": [
                {"key": ("GET", "static-qa.urbani.io", "/app/v2/support/url"), "name": "support url", "auth": None},
                {"key": ("POST", "static-qa.urbani.io", "/app/g/rates/v3"), "name": "rates v3", "auth": None,
                 "body": {"rate_type": "ORDINARIA"}},
            ],
        },
        {
            "app": "gps",
            "description": "KMZ generation for a known route; reads route data, writes nothing.",
            "requests": [
                {"key": ("POST", "gps-qa.urbani.io", "/app/kmz"), "name": "kmz", "auth": None,
                 "body": {"branch": "Ruta 211 Directa York", "route": "RUTA 211", "type": "RUTA EXPRESS"}},
                {"key": ("POST", "gps-qa.urbani.io", "/app/kmz/line"), "name": "kmz line", "auth": None,
                 "body": {"branch": "Ruta 211 Directa York", "route": "RUTA 211", "type": "RUTA EXPRESS"}},
            ],
        },
    ],
    "authenticated": [
        {
            "app": "auth",
            "identity": "app",
            "description": "identity: app. Signs the QA test user in by pin and stores user_token as token-app for the folders below.",
            "requests": [
                {"key": ("POST", "{{host-app-node-qa-auth}}", "/app/p/user/auth-status"), "name": "auth status", "auth": None,
                 "body": {"phone": "{{qa_phone}}"}},
                {"key": ("POST", "{{host-app-node-qa-auth}}", "/app/p/sign-in"), "name": "sign-in", "auth": None,
                 "headers": [("version", "0"), ("os", "0"), ("deviceid", "{{qa_device_id}}")],
                 # phone is numeric in the export; the raw string keeps it unquoted.
                 "body_raw": '{\n    "pin": "{{qa_pin}}",\n    "phone": {{qa_phone}},\n    "firebase_id": "{{qa_firebase_id}}",\n    "firebase_cm": "{{qa_firebase_cm}}"\n}',
                 "pre": SIGN_IN_PRE, "test": SIGN_IN_TEST},
                {"key": ("GET", "{{host-app-node-qa-auth}}", "/app/p/get-info-user"), "name": "get-info-user", "auth": "token-app"},
            ],
        },
        {
            "app": "main",
            "identity": "app",
            "description": "identity: app",
            "requests": [
                {"key": ("GET", "{{host-app-node-qa}}", "/app/g/config/v2"), "name": "config v2", "auth": "token-app"},
                {"key": ("GET", "{{host-app-node-qa}}", "/app/rpm/favorite-service"), "name": "favorite services", "auth": "token-app"},
            ],
        },
        {
            "app": "info",
            "identity": "app",
            "description": "identity: app",
            "requests": [
                {"key": ("GET", "{{host-app-info-qa}}", "/app/histories/filters"), "name": "histories filters", "auth": "token-app"},
                {"key": ("POST", "{{host-app-info-qa}}", "/app/histories/movements"), "name": "histories movements", "auth": "token-app", "body": {}},
                {"key": ("POST", "{{host-app-info-qa}}", "/app/histories/graphics"), "name": "histories graphics", "auth": "token-app", "body": {}},
            ],
        },
        {
            "app": "static-cdd",
            "identity": "app",
            "description": "identity: app. The export used the main app's user token here; confirm static-cdd accepts it.",
            "requests": [
                {"key": ("GET", "{{urbani-static-cdd-qa}}", "/api/v1/mobility/info"), "name": "mobility info", "auth": "token-app"},
                {"key": ("GET", "{{urbani-static-cdd-qa}}", "/api/v1/urbicoins/config"), "name": "urbicoins config", "auth": "token-app"},
                {"key": ("GET", "{{urbani-static-cdd-qa}}", "/api/v1/config/versions"), "name": "config versions", "auth": "token-app"},
                {"key": ("GET", "{{urbani-static-cdd-qa}}", "/api/v1/messages"), "name": "messages", "auth": "token-app"},
            ],
        },
        {
            "app": "media-manager",
            "identity": "app",
            "description": "identity: app. The export sent a user token in a literal header; confirm media-manager accepts token-app.",
            "requests": [
                {"key": ("GET", "media-manager-qa.urbani.io", "/campaigns/userCampaigns"), "name": "user campaigns", "auth": "token-app"},
            ],
        },
        {
            "app": "eventos",
            "identity": "events",
            "description": "identity: events. Logs in with the eventos QA account and stores access_token as token-event.",
            "requests": [
                {"key": ("POST", "{{host-event-qa}}", "/auth/login"), "name": "login", "auth": None,
                 "body": {"email": "{{qa_events_email}}", "password": "{{qa_events_password}}"},
                 "test": EVENTS_LOGIN_TEST},
                {"key": ("GET", "{{host-event-qa}}", "/events"), "name": "list events", "auth": "token-event"},
                # The export only has this against the dev host; same route on QA.
                {"key": ("GET", "{{host-event-dev}}", "/event-categories"), "name": "list categories", "auth": "token-event"},
            ],
        },
    ],
}

# Headers that never travel: credentials are variables, and content type
# follows the rebuilt body.
DROPPED_HEADERS = {"authorization", "content-type", "content-length", "host", "cookie"}

JWT = re.compile(r"eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}")
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")


def stable_id(name: str) -> str:
    return str(uuid.uuid5(uuid.NAMESPACE_URL, f"urbani-api-tests/{name}"))


def script(listen, lines):
    return {"listen": listen, "script": {"type": "text/javascript", "exec": list(lines)}}


def index_export(export):
    """(method, host token, path) -> request item, walking every folder."""
    found = {}

    def walk(items):
        for it in items:
            if "item" in it:
                walk(it["item"])
                continue
            req = it.get("request")
            if isinstance(req, str):
                req = {"method": "GET", "url": req}
            url = req.get("url")
            raw = url if isinstance(url, str) else (url or {}).get("raw", "")
            m = re.match(r"^\s*(?:https?://)?([^/?#\s]+)(/[^?#\s]*)?", raw or "")
            if not m:
                continue
            key = (req.get("method", "GET").upper(), m.group(1), m.group(2) or "/")
            found.setdefault(key, (it, req))

    walk(export.get("item", []))
    return found


def kept_query(req):
    url = req.get("url")
    if isinstance(url, str) or not url:
        return []
    return [
        {"key": q.get("key"), "value": q.get("value", "")}
        for q in url.get("query", []) or []
        if q.get("key") and not q.get("disabled")
    ]


def kept_headers(req, overrides):
    if overrides is not None:
        return [{"key": k, "value": v} for k, v in overrides]
    return [
        {"key": h["key"], "value": h.get("value", "")}
        for h in req.get("header", []) or []
        if h.get("key") and h["key"].lower() not in DROPPED_HEADERS and not h.get("disabled")
    ]


def build_request(app, spec, source_req):
    method, _, path = spec["key"]
    query = kept_query(source_req)
    raw = f"{{{{host-{app}}}}}{path}"
    if query:
        raw += "?" + "&".join(f"{q['key']}={q['value']}" for q in query)

    request = {
        "method": method,
        "header": kept_headers(source_req, spec.get("headers")),
        "url": {
            "raw": raw,
            "host": [f"{{{{host-{app}}}}}"],
            "path": [p for p in path.split("/") if p],
        },
    }
    if query:
        request["url"]["query"] = query

    token = spec.get("auth")
    if token:
        request["auth"] = {"type": "bearer", "bearer": [{"key": "token", "value": f"{{{{{token}}}}}", "type": "string"}]}
    else:
        request["auth"] = {"type": "noauth"}

    body_raw = spec.get("body_raw")
    if body_raw is None and "body" in spec:
        body_raw = json.dumps(spec["body"], indent=4, ensure_ascii=False)
    if body_raw is not None:
        request["body"] = {"mode": "raw", "raw": body_raw, "options": {"raw": {"language": "json"}}}
        if not any(h["key"].lower() == "content-type" for h in request["header"]):
            request["header"].append({"key": JSON_HEADER[0], "value": JSON_HEADER[1]})

    events = []
    if spec.get("pre"):
        events.append(script("prerequest", spec["pre"]))
    events.append(script("test", spec.get("test", STATUS_2XX)))

    return {
        "name": spec["name"],
        "event": events,
        "request": request,
        "response": [],
    }


def build_collection(tier, folders, found, missing):
    items = []
    for folder in folders:
        requests = []
        for spec in folder["requests"]:
            hit = found.get(spec["key"])
            if hit is None:
                missing.append((tier, folder["app"], spec["key"]))
                continue
            requests.append(build_request(folder["app"], spec, hit[1]))
        if requests:
            items.append({"name": folder["app"], "description": folder.get("description", ""), "item": requests})
    return {
        "info": {
            "_postman_id": stable_id(f"collection/{tier}"),
            "name": f"urbani {tier}",
            "description": (
                f"QA-safe {tier} requests curated from the team's Postman export by "
                "tests/api/curate.py. Edit SELECTION there, not this file."
            ),
            "schema": SCHEMA,
        },
        "event": [script("prerequest", COLLECTION_PREREQUEST), script("test", COLLECTION_TEST)],
        "item": items,
        "variable": [],
    }


def leaked(text):
    problems = []
    if JWT.search(text):
        problems.append("a JWT")
    if EMAIL.search(text):
        problems.append("an e-mail address")
    return problems


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--raw", default=str(REPO / "urbani.postman_collection.json"), help="the Postman export to read")
    parser.add_argument("--out", default=str(HERE / "collections"), help="where to write the collections")
    parser.add_argument("--strict", action="store_true", help="fail when a selected request is missing from the export")
    args = parser.parse_args()

    raw_path = Path(args.raw)
    if not raw_path.exists():
        print(f"export not found: {raw_path}", file=sys.stderr)
        print("Export the 'urbani' collection from Postman (v2.1) and pass it with --raw.", file=sys.stderr)
        return 1

    export = json.loads(raw_path.read_text())
    found = index_export(export)
    missing = []
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)

    for tier, folders in SELECTION.items():
        collection = build_collection(tier, folders, found, missing)
        text = json.dumps(collection, indent=2, ensure_ascii=False) + "\n"
        problems = leaked(text)
        if problems:
            print(f"refusing to write {tier}: output contains {' and '.join(problems)}", file=sys.stderr)
            return 1
        target = out / f"{tier}.postman_collection.json"
        target.write_text(text)
        count = sum(len(f["item"]) for f in collection["item"])
        print(f"wrote {target.relative_to(REPO)}: {count} requests in {len(collection['item'])} folders")

    if missing:
        print(f"\n{len(missing)} selected request(s) are not in this export:")
        for tier, app, key in missing:
            print(f"  {tier:14s} {app:14s} {key[0]:5s} {key[1]}{key[2]}")
        if args.strict:
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
