#!/usr/bin/env bash
# Collect what the changelog check needs from the pull request: its fragment at the PR
# head (if it has one) and the changed paths under .changes/. Both come from the API, so
# no pull request code is checked out.
#
# Inputs (env): GH_TOKEN, GITHUB_REPOSITORY, RUNNER_TEMP, HEAD_SHA, PR
# Writes: ${RUNNER_TEMP}/changes/preview/<PR>.json and ${RUNNER_TEMP}/changed-paths.tsv
set -euo pipefail

fragment="${RUNNER_TEMP}/changes/preview/${PR}.json"
errors="${RUNNER_TEMP}/fragment.err"
mkdir -p "$(dirname "$fragment")"

# A missing fragment (404) is a normal case that the check reports; any other error is not.
if ! gh api "repos/${GITHUB_REPOSITORY}/contents/.changes/preview/${PR}.json?ref=${HEAD_SHA}" \
     -H 'Accept: application/vnd.github.raw' > "$fragment" 2> "$errors"; then
  grep -q 'HTTP 404' "$errors" || { cat "$errors" >&2; exit 1; }
  rm -f "$fragment"
fi

gh api --paginate "repos/${GITHUB_REPOSITORY}/pulls/${PR}/files?per_page=100" \
  --jq '.[] | (select(.filename | startswith(".changes/")) | "\(.status)\t\(.filename)"), (select((.previous_filename // "") | startswith(".changes/")) | "removed\t\(.previous_filename)")' \
  > "${RUNNER_TEMP}/changed-paths.tsv"
