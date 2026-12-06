#!/usr/bin/env bash
#
# Run the API tests against one environment, from anywhere: a laptop, CodeBuild,
# or any CI that can run bash and node. Everything arrives through environment
# variables, so no runner-specific syntax lives here.
#
#   API_TEST_ENV          environment file to use (default: qa)
#   API_TEST_APPS         "all" or a comma/space list of app slugs (default: all)
#   API_TEST_SERVICE_ARN  an ECS service ARN; its app slug is tested (overrides APPS)
#   API_TEST_TIERS        subset of "health,public,authenticated" (default: all three)
#   API_TEST_REPORT_DIR   where JUnit XML lands (default: tests/api/reports)
#   ECS_NAME_PREFIX       prefix of cluster and service names (default: urbaniqa-qa)
#   NEWMAN                command to run newman (default: newman, else npx newman@6)
#
#   QA_PHONE QA_PIN QA_FIREBASE_ID [QA_FIREBASE_CM QA_DEVICE_ID]   auth-qa identity
#   QA_EVENTS_EMAIL QA_EVENTS_PASSWORD                             eventos identity
#   CI_HEADER_NAME CI_HEADER_VALUE                                 Cloudflare skip
#
# The authenticated tier only runs the folders whose identity is present, and
# says which ones it skipped. Exit status is non-zero when any request failed.
#
#   tests/api/run.sh                                  # everything, qa
#   API_TEST_APPS=coupons tests/api/run.sh            # one app
#   API_TEST_TIERS=health tests/api/run.sh            # smoke only

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
env_name="${API_TEST_ENV:-qa}"
env_file="${here}/environments/${env_name}.postman_environment.json"
report_dir="${API_TEST_REPORT_DIR:-${here}/reports}"
tiers="${API_TEST_TIERS:-health,public,authenticated}"
prefix="${ECS_NAME_PREFIX:-urbaniqa-qa}"
apps="${API_TEST_APPS:-all}"

say()  { printf '%s\n' "$*"; }
note() { printf '>> %s\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 2; }

[ -f "${env_file}" ] || die "no environment file ${env_file}; run: python3 tests/api/generate.py"

# --- which newman ----------------------------------------------------------
if [ -n "${NEWMAN:-}" ]; then
  # shellcheck disable=SC2206
  newman=(${NEWMAN})
elif command -v newman >/dev/null 2>&1; then
  newman=(newman)
elif command -v npx >/dev/null 2>&1; then
  newman=(npx --yes newman@6)
else
  die "newman not found: npm install -g newman, or set NEWMAN"
fi

# --- which apps ------------------------------------------------------------
# An ECS deployment event names the service; the slug sits between the
# platform prefix and -svc: service/<prefix>-<app>-cluster/<prefix>-<app>-svc
if [ -n "${API_TEST_SERVICE_ARN:-}" ]; then
  service="${API_TEST_SERVICE_ARN##*/}"
  apps="${service#"${prefix}-"}"
  apps="${apps%-svc}"
  note "deployment of ${service}: testing ${apps}"
fi

all_apps="$(python3 - "${env_file}" <<'PY'
import json, sys
env = json.load(open(sys.argv[1]))
print(" ".join(v["key"][len("host-"):] for v in env["values"] if v["key"].startswith("host-")))
PY
)"

if [ "${apps}" = "all" ]; then
  selected="${all_apps}"
else
  selected="$(printf '%s' "${apps}" | tr ',' ' ')"
  for app in ${selected}; do
    case " ${all_apps} " in
      *" ${app} "*) ;;
      *) die "unknown app '${app}'; known: ${all_apps}" ;;
    esac
  done
fi

# --- pre-flight: does each hostname resolve? --------------------------------
# A hostname that does not exist yet fails every request with ENOTFOUND; naming
# it here saves reading the newman output to find out.
say "environment: ${env_name}   apps: ${selected}"
python3 - "${env_file}" ${selected} <<'PY'
import json, socket, sys
env = {v["key"]: v["value"] for v in json.load(open(sys.argv[1]))["values"]}
for app in sys.argv[2:]:
    host = env.get(f"host-{app}", "").replace("https://", "").replace("http://", "")
    try:
        socket.gethostbyname(host); state = "resolves"
    except OSError:
        state = "NO DNS"
    print(f"  {app:16s} {host:36s} {state}")
PY

# --- identities ------------------------------------------------------------
have_app_identity=false
have_events_identity=false
[ -n "${QA_PHONE:-}" ] && [ -n "${QA_PIN:-}" ] && [ -n "${QA_FIREBASE_ID:-}" ] && have_app_identity=true
[ -n "${QA_EVENTS_EMAIL:-}" ] && [ -n "${QA_EVENTS_PASSWORD:-}" ] && have_events_identity=true

env_args=()
pass_env() {  # PROCESS_VAR postman_variable
  local value="${!1:-}"
  [ -n "${value}" ] && env_args+=(--env-var "$2=${value}")
  return 0
}
pass_env QA_PHONE qa_phone
pass_env QA_PIN qa_pin
pass_env QA_FIREBASE_ID qa_firebase_id
pass_env QA_FIREBASE_CM qa_firebase_cm
pass_env QA_DEVICE_ID qa_device_id
pass_env QA_EVENTS_EMAIL qa_events_email
pass_env QA_EVENTS_PASSWORD qa_events_password
pass_env CI_HEADER_NAME ci_header_name
pass_env CI_HEADER_VALUE ci_header_value

# --- folders of a collection, filtered by app and identity -----------------
folders_for() {  # collection tier -> folder names, one per line
  python3 - "$1" "$2" "${have_app_identity}" "${have_events_identity}" ${selected} <<'PY'
import json, sys
path, tier, have_app, have_events, *apps = sys.argv[1:]
have = {"app": have_app == "true", "events": have_events == "true"}
for folder in json.load(open(path))["item"]:
    if "item" not in folder or folder["name"] not in apps:
        continue
    desc = folder.get("description", "")
    identity = desc.split("identity:", 1)[1].split(".")[0].strip() if "identity:" in desc else None
    if identity and not have.get(identity, False):
        print(f"SKIP {folder['name']} (no {identity} identity)")
    else:
        print(f"RUN {folder['name']}")
PY
}

mkdir -p "${report_dir}"
color_args=()
if [ -n "${CI:-}" ] || [ -n "${CODEBUILD_BUILD_ID:-}" ] || [ ! -t 1 ]; then
  color_args=(--color off)
fi

failed=()
ran=()
skipped=()

for tier in $(printf '%s' "${tiers}" | tr ',' ' '); do
  collection="${here}/collections/${tier}.postman_collection.json"
  [ -f "${collection}" ] || die "no collection for tier '${tier}': ${collection}"

  folder_args=()
  while IFS= read -r line; do
    case "${line}" in
      RUN\ *)  folder_args+=(--folder "${line#RUN }") ;;
      SKIP\ *) skipped+=("${tier}: ${line#SKIP }") ;;
    esac
  done < <(folders_for "${collection}" "${tier}")

  if [ ${#folder_args[@]} -eq 0 ]; then
    note "${tier}: nothing to run for ${selected}"
    continue
  fi

  note "${tier}: ${folder_args[*]//--folder /}"
  if "${newman[@]}" run "${collection}" \
      --environment "${env_file}" \
      ${folder_args[@]+"${folder_args[@]}"} \
      ${env_args[@]+"${env_args[@]}"} \
      ${color_args[@]+"${color_args[@]}"} \
      --timeout-request 30000 \
      --reporters cli,junit \
      --reporter-junit-export "${report_dir}/${tier}.xml"; then
    ran+=("${tier}: passed")
  else
    ran+=("${tier}: FAILED")
    failed+=("${tier}")
  fi
done

say ""
say "summary (${env_name}, apps: ${selected})"
# ${arr[@]+"${arr[@]}"}: an empty array is "unbound" to bash 3.2 under set -u.
for line in ${ran[@]+"${ran[@]}"}; do say "  ${line}"; done
for line in ${skipped[@]+"${skipped[@]}"}; do say "  skipped ${line}"; done
say "  reports: ${report_dir}"

[ ${#failed[@]} -eq 0 ] || exit 1
