#!/usr/bin/env bash
#
# Everything that must hold before tests/api is committed or shipped to CI:
#
#   - every collection and environment file parses as JSON
#   - the environment and health collection match stacks/30-app/envs/*.tfvars
#   - nothing committed carries a JWT, a bearer literal or an e-mail address
#
# Run by `make api-check`. Needs no credentials and no network.

set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
status=0

for f in "${here}"/collections/*.json "${here}"/environments/*.json; do
  if ! python3 -m json.tool "${f}" >/dev/null 2>&1; then
    echo "not valid JSON: ${f}"
    status=1
  fi
done

python3 "${here}/generate.py" --check || status=1

# Collections and environments are committed; the raw export is not. A token
# or address in either means something was pasted around the curator.
if grep -rnE 'eyJ[A-Za-z0-9_-]{8,}\.eyJ|Bearer [A-Za-z0-9._-]{20,}|[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' \
     "${here}/collections" "${here}/environments"; then
  echo "credential-looking content above must not be committed"
  status=1
fi

if [ "${status}" -eq 0 ]; then
  echo "tests/api: ok"
fi
exit "${status}"
