#!/usr/bin/env bash
# Mark pre-merge/verdict pending when a Checks run starts, so an old success cannot be
# merged while the pull request is checked again. The recorded ABI result is kept in the
# description, so the next run can still skip the ABI check.
#
# Does nothing unless this run's own pull request is open, or when this Checks run
# attempt or a newer one has already posted a status.
#
# Inputs (env): GH_TOKEN, GITHUB_REPOSITORY, HEAD_SHA, HEAD_REPO, HEAD_BRANCH, CHECKS_URL,
#   PRS (the run's pull requests as JSON)
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# The run's own pull requests when GitHub lists them (same-repository branches), else
# an open pull request from this head branch at this commit (a fork).
open_prs="$(gh pr list --repo "$GITHUB_REPOSITORY" --state open --limit 1000 \
              --json number,headRefOid,headRefName,headRepositoryOwner,headRepository \
            | jq --argjson prs "$PRS" --arg sha "$HEAD_SHA" --arg branch "$HEAD_BRANCH" --arg repo "$HEAD_REPO" \
                '[.[] | select(.headRefOid == $sha)
                      | select(if ($prs | length) > 0
                               then (.number | IN($prs[].number))
                               else (.headRefName == $branch and (.headRepositoryOwner.login + "/" + .headRepository.name) == $repo)
                               end)] | length')"
[[ "$open_prs" != 0 ]] || exit 0

load_latest_verdict
[[ "$(run_key "$V_URL")" -lt "$(run_key "$CHECKS_URL")" ]] || exit 0

kept=""
if [[ "$V_DESC" == "ABI vs "*";"* ]]; then
  kept="${V_DESC%%;*}; "
fi

gh api --method POST "repos/${GITHUB_REPOSITORY}/statuses/${HEAD_SHA}" \
  -f state=pending -f context=pre-merge/verdict -f "description=${kept}checks are running" \
  -f "target_url=${CHECKS_URL}" > /dev/null
