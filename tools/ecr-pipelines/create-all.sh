#!/usr/bin/env bash
#
# Create every unit listed in units.tsv. Idempotent: re-running skips what exists.
#
#   AWS_PROFILE=urbani-prod ./create-all.sh --dry-run             # validate and show the plan
#   AWS_PROFILE=urbani-prod ./create-all.sh                       # create what is missing
#   AWS_PROFILE=urbani-prod ./create-all.sh --migrate             # also bring existing pipelines to
#                                                               # Source,Build(CodeBuild),Deploy[,Test]
#   AWS_PROFILE=urbani-prod ./create-all.sh --dry-run --migrate   # show what --migrate would touch
#
# Every row is validated before anything is created, so a typo in one line is
# reported up front rather than after six units already exist.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
units="${here}/units.tsv"
dry_run=false
migrate=false
for arg in "$@"; do
  case "$arg" in
    --dry-run|-n) dry_run=true ;;
    --migrate)    migrate=true ;;
    -h|--help)    sed -n '2,10p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "unknown option: $arg (use --dry-run and/or --migrate)" >&2; exit 2 ;;
  esac
done
# --migrate lets create-ecr-pipeline.sh rewrite an existing pipeline's stages:
# Build onto the CodeBuild multi-arch project, plus the Deploy stage and, when
# stacks/35-ci exists, the Test stage. Without it, existing pipelines are
# reported and left alone. CloudFormation-owned pipelines are never touched.
$migrate && export UPDATE_EXISTING=1

# Fields are split on any whitespace, not on tabs alone: editors silently turn
# tabs into spaces, and with IFS=$'\t' that puts the whole line into $app and
# leaves the repo empty — which fails inside the per-unit script with a message
# that does not say which line was wrong. No field here can contain a space.
rows=()
lineno=0
errors=()
seen_apps=""

while IFS= read -r raw || [[ -n "$raw" ]]; do
  lineno=$((lineno + 1))
  line="${raw%%#*}"                                   # strip trailing comments
  [[ -z "${line//[[:space:]]/}" ]] && continue        # blank or comment-only
  read -r app repo branch extra <<<"$line"

  if [[ -z "${repo:-}" ]]; then
    errors+=("line ${lineno}: '${app}' has no repository id  ->  ${raw}")
    continue
  fi
  if [[ -n "${extra:-}" ]]; then
    errors+=("line ${lineno}: more than three fields (app repo branch)  ->  ${raw}")
    continue
  fi
  # ECR repository names and S3 bucket names are lowercase-only, and
  # stacks/30-app validates app slugs the same way.
  if [[ ! "$app" =~ ^[a-z][a-z0-9-]{1,23}$ ]]; then
    errors+=("line ${lineno}: app '${app}' must be lowercase letters, digits and hyphens, 2-24 chars (ECR and S3 reject capitals)")
    continue
  fi
  if [[ ! "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
    errors+=("line ${lineno}: repo '${repo}' is not <org>/<repo>")
    continue
  fi
  if [[ " ${seen_apps} " == *" ${app} "* ]]; then
    errors+=("line ${lineno}: app '${app}' is listed twice")
    continue
  fi
  seen_apps="${seen_apps} ${app}"
  rows+=("${app}|${repo}|${branch:-qa-main}")
done < "$units"

if (( ${#errors[@]} )); then
  echo "units.tsv has ${#errors[@]} problem(s); nothing was created:" >&2
  printf '  %s\n' "${errors[@]}" >&2
  exit 1
fi
(( ${#rows[@]} )) || { echo "no units in ${units}" >&2; exit 1; }

echo "${#rows[@]} unit(s) to process:"
printf '  %-16s %-40s %s\n' "APP" "REPO" "BRANCH"
for row in "${rows[@]}"; do
  IFS='|' read -r app repo branch <<<"$row"
  note=""
  if aws ecr describe-repositories --repository-names "urbani-prod/${app}" >/dev/null 2>&1; then note="ECR exists"; fi
  provider="$(aws codepipeline get-pipeline --name "urbani-prod-${app}" \
      --query "pipeline.stages[?name=='Build'].actions[0].actionTypeId.provider | [0]" --output text 2>/dev/null || true)"
  stages="$(aws codepipeline get-pipeline --name "urbani-prod-${app}" \
      --query "pipeline.stages[].name" --output text 2>/dev/null | tr '\t' ',' || true)"
  if [[ -n "$provider" && "$provider" != "None" ]]; then
    # Up to date means: builds on CodeBuild and already has the Deploy stage.
    # The Test stage is added when stacks/35-ci exists; its absence is noted
    # by the per-unit script, not here.
    if [[ "$provider" == "CodeBuild" && "$stages" == *",Deploy"* ]]; then note="${note:+${note}, }pipeline ${stages} - up to date"
    elif $migrate; then note="${note:+${note}, }pipeline ${stages} on ${provider} - WILL UPDATE to Source,Build,Deploy[,Test]"
    else note="${note:+${note}, }pipeline ${stages} on ${provider} - kept (add --migrate for Deploy/Test)"; fi
  fi
  printf '  %-16s %-40s %-8s %s\n' "$app" "$repo" "$branch" "${note:+(${note})}"
done
echo

if $dry_run; then
  echo "--dry-run: validated only, nothing created."
  exit 0
fi

failed=()
for row in "${rows[@]}"; do
  IFS='|' read -r app repo branch <<<"$row"
  if ! "${here}/create-ecr-pipeline.sh" "$app" "$repo" "$branch"; then
    failed+=("$app")
    echo "   [FAIL] ${app} - continuing with the rest" >&2
  fi
  echo
done

if (( ${#failed[@]} )); then
  echo "Done, with failures: ${failed[*]}" >&2
  exit 1
fi
echo "All ${#rows[@]} units processed."
