#!/usr/bin/env bash
# Post pre-merge/verdict for a finished Checks run, once decide.sh has worked out the
# verdict and the label job has added the release label. Removes the other release
# labels first.
#
# Posts nothing when decide.sh said so, or when a newer Checks run attempt has set the
# status (pending or final) and will finish it: this run's verdict is out of date.
#
# Inputs (env): GH_TOKEN, GITHUB_REPOSITORY, HEAD_SHA, CHECKS_URL, NEEDS (the decide and
#   label jobs as JSON)
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# $1 is a jq path into NEEDS, e.g. .decide.outputs.pr
need() { jq -r "${1} // \"\"" <<< "$NEEDS"; }

[[ "$(need .decide.outputs.write)" != false ]] || exit 0

load_latest_verdict
if [[ "$(run_key "$V_URL")" -gt "$(run_key "$CHECKS_URL")" ]]; then
  echo "::notice::the verdict status comes from a newer Checks run (${V_URL}); this run writes nothing"
  exit 0
fi

pr="$(need .decide.outputs.pr)"
remove="$(need .decide.outputs.remove)"
state="$(need .decide.outputs.state)"
description="$(need .decide.outputs.desc)"
label_result="$(need .label.result)"
[[ "$label_result" == success || "$label_result" == skipped ]] || label_result=failure

if [[ "$(need .decide.result)" == success && -n "$remove" && "$label_result" != failure ]]; then
  gh pr edit "$pr" --repo "$GITHUB_REPOSITORY" --remove-label "$remove" || label_result=failure
fi

if [[ "$(need .decide.result)" != success ]]; then
  state=failure description="the verdict could not be computed: re-run all jobs"
elif [[ "$label_result" == failure ]]; then
  state=failure description="could not update the labels on #${pr}: re-run all jobs"
fi

gh api --method POST "repos/${GITHUB_REPOSITORY}/statuses/${HEAD_SHA}" \
  -f "state=${state}" -f "context=pre-merge/verdict" -f "description=${description:0:140}" \
  -f "target_url=${CHECKS_URL}" > /dev/null
[[ "$state" == success ]] || { echo "::error::${description}"; exit 1; }
