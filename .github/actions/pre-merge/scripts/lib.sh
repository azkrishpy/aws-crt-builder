#!/usr/bin/env bash
# Helpers shared by the pre-merge scripts. Source it; do not run it.
# Needs GH_TOKEN, GITHUB_REPOSITORY and HEAD_SHA in the environment.

# Sets V_URL and V_DESC to the target URL and description of the newest
# `pre-merge/verdict` status on $HEAD_SHA, or to "" when it has none.
# shellcheck disable=SC2034  # the scripts that source this file read them
load_latest_verdict() {
  local statuses newest
  statuses="$(gh api --paginate "repos/${GITHUB_REPOSITORY}/commits/${HEAD_SHA}/statuses?per_page=100" \
    --jq '.[] | select(.context == "pre-merge/verdict") | [.target_url, .description] | @tsv')"
  newest="$(head -n1 <<< "$statuses")"
  V_URL="" V_DESC=""
  IFS=$'\t' read -r V_URL V_DESC <<< "$newest" || true
}

# Orders Checks run attempts: the run id, then the attempt. A URL without an attempt is
# attempt 1. Anything else (no status yet, another link) is 0.
run_key() {
  if [[ "$1" =~ /runs/([0-9]+)(/attempts/([0-9]+))? ]]; then
    echo $((BASH_REMATCH[1] * 1000 + ${BASH_REMATCH[3]:-1}))
  else
    echo 0
  fi
}

# The ABI result recorded in a status description of the form
#   ABI vs <merge-base> #<pr>: <result>; <reason>
# Prints none when the description is for another merge-base or pull request, or has no
# result (a pending or could-not-compute description).
#   $1 description   $2 merge-base (12 characters)   $3 pull request number
recorded_result() {
  local description="$1" prefix="ABI vs $2 #$3: " result
  if [[ "$description" != "$prefix"* ]]; then
    echo none
    return
  fi
  result="${description#"$prefix"}"
  result="${result%%;*}"
  if [[ "$result" =~ ^(patch|minor|needs-review|error|untrusted)$ ]]; then
    echo "$result"
  else
    echo none
  fi
}
