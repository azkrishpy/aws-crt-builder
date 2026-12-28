#!/usr/bin/env bash
# Decide whether the ABI check has to run for this pull request, and find the merge-base
# it compares with. The check is skipped when this commit, merge-base and pull request
# already have a recorded result; an error is only retried on a re-run.
#
# Inputs (env): GH_TOKEN, GITHUB_REPOSITORY, HEAD_SHA, BASE_REF, PR, RUN_ATTEMPT
# Outputs: run_abi (true or false), merge-base (full commit id)
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

merge_base="$(gh api "repos/${GITHUB_REPOSITORY}/compare/${BASE_REF}...${HEAD_SHA}" --jq '.merge_base_commit.sha')"
load_latest_verdict
recorded="$(recorded_result "$V_DESC" "${merge_base:0:12}" "$PR")"

run_abi=false
if [[ "$recorded" == none ]]; then
  run_abi=true
elif [[ "$recorded" == error && "$RUN_ATTEMPT" -gt 1 ]]; then
  run_abi=true
fi

echo "ABI result for ${HEAD_SHA} vs ${merge_base:0:12} (${BASE_REF}): ${recorded}; run the ABI check: ${run_abi}"
{
  echo "run_abi=${run_abi}"
  echo "merge-base=${merge_base}"
} >> "$GITHUB_OUTPUT"
