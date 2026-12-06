# API tests

HTTP checks against a running environment, through its public hostnames, the
way the apps' clients reach them. One script runs them anywhere that has bash,
python3 and node: a laptop, the CodeBuild runner that
[`stacks/35-ci`](../../stacks/35-ci) creates, or any other CI. Nothing here
knows which of those it is running in.

```bash
make api-test                                  # every app, every tier, qa
make api-test APP=coupons                      # one app
make api-test APP=auth,main TIERS=health       # smoke only
```

The first run downloads newman through `npx`; `npm install -g newman` makes it
permanent.

## What runs

| Tier | Collection | Needs | What it asserts |
|---|---|---|---|
| `health` | `collections/health.postman_collection.json` | nothing | each app's target-group health path answers within its own matcher, over the public hostname |
| `public` | `collections/public.postman_collection.json` | nothing | reads that take no identity return 2xx |
| `authenticated` | `collections/authenticated.postman_collection.json` | a QA identity | a sign-in returns a token, and reads with that token return 2xx |

Every request also asserts that it was not answered by the Cloudflare
challenge page, as its own named check, so a WAF problem does not read like
an application failure.

Each collection has one top-level folder per app, named by the app slug. The
runner selects folders by app, so `APP=coupons` runs only what belongs to
coupons across all tiers, and an app with nothing in a tier is skipped.

## Where the files come from

Nothing under `collections/` or `environments/` is written by hand.

- **`generate.py`** reads `stacks/30-app/envs/*.tfvars` and writes the
  environment (`host-<app>` = `https://` + the app's first host header) and
  the health collection (its `health_check_path` and matcher). A new app is
  covered the moment its tfvars exist. `--check` fails when the committed
  files no longer match the tfvars; `make api-check` runs it.
- **`curate.py`** reads the team's Postman export (`urbani.postman_collection.json`
  at the repository root, never committed) and writes the public and
  authenticated collections from the allow-list `SELECTION` at the top of the
  file. Hosts become `{{host-<app>}}`, bearer tokens become `{{token-app}}` or
  `{{token-event}}` captured at sign-in, bodies are rebuilt around `{{qa_*}}`
  variables, and saved responses are dropped. A JWT or an e-mail address in
  the output aborts the run.

To add a request to CI: add it to `SELECTION`, keyed by the URL it has in the
export, and run `make api-collections`. To take a request out, remove it
there. Reviewing `curate.py` is reviewing what CI does to QA.

What is deliberately not selected: anything that moves balance or points,
creates coupons, recharges, sends an OTP or SMS, or calls a third party
(Conekta, Cedix). The export's `urbani-finansas` folder matches
`urbani-financial-transactions`, not the wallet app, so wallet has health only
until someone adds a wallet request.

## Variables

Hosts come from the environment file. Everything else arrives through the
process environment, which `run.sh` turns into newman `--env-var` flags; no
value is written to disk.

| Process variable | Postman variable | Used by |
|---|---|---|
| `QA_PHONE`, `QA_PIN`, `QA_FIREBASE_ID` | `qa_phone`, `qa_pin`, `qa_firebase_id` | auth-qa sign-in, then main, info, static-cdd, media-manager |
| `QA_FIREBASE_CM`, `QA_DEVICE_ID` | `qa_firebase_cm`, `qa_device_id` | optional; default to `QA_FIREBASE_ID` and `ci-newman` |
| `QA_EVENTS_EMAIL`, `QA_EVENTS_PASSWORD` | `qa_events_email`, `qa_events_password` | eventos-qa login, then its reads |
| `CI_HEADER_NAME`, `CI_HEADER_VALUE` | `ci_header_name`, `ci_header_value` | added to every request when set; what a Cloudflare WAF skip rule keys on |

A folder whose identity is missing is reported as skipped, not failed. In
CodeBuild these come from the Secrets Manager secret the stack creates
(`qa/ci/api-tests`), as a JSON object with these same keys.

Runner knobs: `API_TEST_ENV` (default `qa`), `API_TEST_APPS` (`all` or a
comma list), `API_TEST_TIERS`, `API_TEST_SERVICE_ARN` (an ECS service ARN;
its app is tested), `API_TEST_REPORT_DIR`, `NEWMAN` (the command to run).

## Reports

`reports/<tier>.xml` in JUnit format after every run, which CodeBuild shows
as a test report and any CI can parse. The directory is not committed.

## Cloudflare

The QA hostnames sit behind Cloudflare with a managed challenge that answers
non-browser clients with a 403 page. Whether newman gets through differs by
hostname today, and the "not blocked by the Cloudflare challenge" assertion
is what tells. For CI to be reliable, the zone needs a WAF custom rule that
skips the challenge for the runner, by either:

- the two NAT addresses the runner egresses from (`make ci-output` prints
  them under `cloudflare_allowlist`), or
- a request header, whose name and value go into the identities secret as
  `CI_HEADER_NAME` and `CI_HEADER_VALUE`.

A laptop run goes through only if its own address or the header is allowed.

## Checks before committing

```bash
make api-check
```

Parses every JSON file, confirms the environment and health collection match
the app tfvars, and greps the committed files for tokens, bearer literals and
e-mail addresses. `make ci-apply` runs it first, since that is what ships the
files to CodeBuild.
