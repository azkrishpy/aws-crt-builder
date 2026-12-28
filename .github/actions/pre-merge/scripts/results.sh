#!/usr/bin/env bash
# Save the result of every pre-merge job, with the pull request they were for, so the
# verdict run can read them. That run has a write token; this one may not.
#
# Inputs (env): RUNNER_TEMP, NEEDS (the jobs' results as JSON), PR, BASE_REF, PR_STATE
# Writes: ${RUNNER_TEMP}/results/results.json
set -euo pipefail

mkdir -p "${RUNNER_TEMP}/results"
jq -n --argjson pr "$PR" --arg base "$BASE_REF" --arg state "$PR_STATE" --argjson needs "$NEEDS" \
  '{pr: $pr, base: $base, state: $state, needs: $needs}' > "${RUNNER_TEMP}/results/results.json"
