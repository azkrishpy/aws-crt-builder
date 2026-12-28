#!/usr/bin/env bash
# Decide the pre-merge verdict for a finished Checks run. Changes nothing on GitHub: the
# label job and publish.sh act on what this prints.
#
# The Checks run may come from a fork, so the results it saved are not trusted. Only known
# values are read from them; the pull request, its labels and its files come from the API.
#
# Inputs (env): GH_TOKEN, GITHUB_REPOSITORY, RUNNER_TEMP, HEAD_SHA, HEAD_REPO, HEAD_BRANCH,
#   CHECKS_URL (the Checks run attempt), FORK (true when the run is from a fork)
# Outputs:
#   write   false when this run must change nothing (everything else is then unset)
#   pr      the pull request number
#   add     the release label to add, if any
#   remove  the release labels to remove, comma separated
#   state   the status to post: success or failure
#   desc    its description: "ABI vs <merge-base> #<pr>: <result>; <reason>"
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

results_file="${RUNNER_TEMP}/results/results.json"
release_labels='patch|minor|needs-review'
# Files whose code runs in the ABI build.
build_files='(^|/)CMakeLists\.txt(\.in)?$|\.cmake(\.in)?$|^cmake/|^builder\.json$|^\.builder/|CMake(User)?Presets\.json$|^\.gitmodules$'

# What the ABI check found, set by read_abi_result: patch, minor, needs-review, untrusted,
# error, or none when there is nothing to record.
found=none
# Set when a fork pull request edits .github/ or is too large to check.
forged=false

output() { echo "$1" >> "$GITHUB_OUTPUT"; }

# True when a label named $1 is on the pull request, ignoring case ($1 may be a|b).
has_label() { grep -qxiE "$1" <<< "$labels"; }

# The release label that matches a result.
label_for() {
  case "$1" in
    patch | minor) echo "$1" ;;
    needs-review | untrusted) echo needs-review ;;
    *) echo "" ;;
  esac
}

# Stop, changing nothing, unless this run's pull request is the one named in the results,
# is still open, and no newer Checks run attempt owns the status.
require_current_run() {
  pr="$(jq -r '.pr' "$results_file")"
  [[ "$pr" =~ ^[0-9]+$ ]] || { echo "::error::bad pull request number"; exit 1; }
  output "pr=${pr}"

  local facts sha state repo branch
  facts="$(gh pr view "$pr" --repo "$GITHUB_REPOSITORY" \
    --json headRefOid,baseRefName,state,headRefName,headRepositoryOwner,headRepository \
    -q '"\(.headRefOid) \(.baseRefName) \(.state) \(.headRepositoryOwner.login)/\(.headRepository.name) \(.headRefName)"')"
  read -r sha base_ref state repo branch <<< "$facts"

  # The pull request must be this run's: same head repository, branch and commit.
  if [[ "$sha $base_ref $state $repo $branch" != "$HEAD_SHA $(jq -r '.base // ""' "$results_file") OPEN $HEAD_REPO $HEAD_BRANCH" \
        || "$(jq -r '.state // ""' "$results_file")" != open ]]; then
    echo "::notice::#${pr} is now ${state} at ${repo}:${branch} ${sha} ${base_ref}; this run is for ${HEAD_REPO}:${HEAD_BRANCH} ${HEAD_SHA} and writes nothing"
    output "write=false"
    exit 0
  fi

  load_latest_verdict
  if [[ "$(run_key "$V_URL")" -gt "$(run_key "$CHECKS_URL")" ]]; then
    echo "::notice::the verdict status comes from a newer Checks run (${V_URL}); this run writes nothing"
    output "write=false"
    exit 0
  fi
  output "write=true"
}

# Set found to what this run's ABI check found.
read_abi_result() {
  local abi abi_label abi_base count files
  abi="$(jq -r '.needs.abi.result // "failure"' "$results_file")"
  abi_label="$(jq -r '.needs.abi.outputs.label // ""' "$results_file")"
  abi_base="$(jq -r '.needs.abi.outputs["base-sha"] // "" | .[0:12]' "$results_file")"
  if [[ -z "$abi_base" ]]; then
    abi_base="$(jq -r '.needs.plan.outputs["merge-base"] // "" | .[0:12]' "$results_file")"
  fi

  # A fork pull request that edits .github/ could have forged every result, so it cannot
  # pass. One that edits build files runs its own code in the ABI build, so its result
  # cannot be trusted either. Both count as untrusted, which gets the needs-review label.
  # The files API lists at most 3000 files.
  if [[ "$FORK" == true ]]; then
    count="$(gh pr view "$pr" --repo "$GITHUB_REPOSITORY" --json changedFiles -q .changedFiles)"
    files="$(gh api --paginate "repos/${GITHUB_REPOSITORY}/pulls/${pr}/files?per_page=100" \
      --jq '.[] | .filename, (.previous_filename // empty)')"
    if ((count > 3000)) || grep -qE '^\.github/' <<< "$files"; then
      echo "::warning::#${pr} edits .github/ from a fork, or is too large to check; its results cannot be trusted"
      forged=true abi=success abi_label=untrusted
    elif grep -qE "$build_files" <<< "$files"; then
      echo "::warning::#${pr} edits build files from a fork; treating the ABI result as untrusted"
      abi=success abi_label=untrusted
    fi
  fi

  case "$abi" in
    failure | cancelled) found=error ;;
    success)
      if [[ "$abi_label" =~ ^(patch|minor|needs-review|untrusted)$ ]]; then
        found="$abi_label"
      else
        found=error
      fi
      ;;
  esac

  # A result, or an error, from an older merge-base is not this one's.
  if [[ "$abi" != skipped && "$abi_label" != untrusted && "$abi_base" != "$merge_base" ]]; then
    echo "::notice::the ABI check compared with ${abi_base}, not ${merge_base}; its result is not recorded"
    found=none
  fi
}

# True when a person added one of the pull request's release labels after its last
# force-push. $1 is the list of its issue events as tab-separated lines.
person_chose_label() {
  local events="$1" pushed label who when
  pushed="$(awk -F'\t' '$1 == "head_ref_force_pushed" { t = $4 } END { print t }' <<< "$events")"
  for label in ${current_labels//,/ }; do
    read -r who when < <(awk -F'\t' -v l="$label" '$1 == "labeled" && $2 == l { w = $3; t = $4 } END { print w, t }' <<< "$events")
    if [[ -n "$who" && "$who" != "github-actions[bot]" && "$when" > "$pushed" ]]; then
      return 0
    fi
  done
  return 1
}

# Work out the release label changes. Sets recorded (the result that will be recorded),
# labels (the pull request's labels after the change) and the add and remove outputs.
#
# A new result replaces the recorded one and relabels the pull request. Otherwise the
# labels are set from the recorded result when they do not match it and no person chose
# them since the last force-push: no release label, a label this workflow added, or one
# a person added before the pull request was force-pushed back to this commit. That keeps
# a maintainer's replacement across later runs.
reconcile_labels() {
  local events add remove
  recorded="$(recorded_result "$V_DESC" "$merge_base" "$pr")"
  labels="$(gh pr view "$pr" --repo "$GITHUB_REPOSITORY" --json labels -q '.labels[].name')"
  current_labels="$(grep -xiE "$release_labels" <<< "$labels" | tr '[:upper:]' '[:lower:]' | paste -sd, || true)"

  if [[ ( "$found" == none || "$found" == "$recorded" ) && "$recorded" != none \
        && "$current_labels" != "$(label_for "$recorded")" ]]; then
    events="$(gh api --paginate "repos/${GITHUB_REPOSITORY}/issues/${pr}/events" \
      --jq '.[] | select(.event == "labeled" or .event == "head_ref_force_pushed") | [.event, (.label.name // "" | ascii_downcase), .actor.login, .created_at] | @tsv')"
    if ! person_chose_label "$events"; then
      found="$recorded"
      recorded=none
    fi
  fi

  if [[ "$found" != none && "$found" != "$recorded" ]]; then
    recorded="$found"
    add="$(label_for "$found")"
    remove="$(grep -xiE "$release_labels" <<< "$labels" | grep -vxiF -- "${add:-none}" | paste -sd, || true)"
    labels="$( (grep -vxiE "$release_labels" <<< "$labels" || true; echo "$add") | sed '/^$/d')"
    output "add=${add}"
    output "remove=${remove}"
  fi
}

# Set state and reason from the pull request's title, labels and check results.
pick_verdict() {
  local title others label_count override failed
  title="$(gh pr view "$pr" --repo "$GITHUB_REPOSITORY" --json title -q .title)"
  # The status is per commit, but the title, fragment and labels are per pull request.
  others="$(gh pr list --repo "$GITHUB_REPOSITORY" --state open --limit 1000 --json number,headRefOid \
    --jq "[.[] | select(.headRefOid == \"${HEAD_SHA}\" and .number != ${pr})] | length")"
  label_count="$(grep -ciE "^(${release_labels})\$" <<< "$labels" || true)"

  # patch or minor over an ABI error or an untrusted result is a maintainer's override.
  override=false
  if [[ "$recorded" =~ ^(error|untrusted)$ ]] && has_label 'patch|minor' && ! has_label needs-review; then
    override=true
  fi
  failed="$(jq -r --argjson override "$override" '.needs | to_entries
    | map(select((.key == "plan" or .key == "abi" or .key == "changelog")
                 and (.value.result == "failure" or .value.result == "cancelled")
                 and ($override == false or .key != "abi")))
    | map(.key + "=" + .value.result) | join(", ")' "$results_file")"

  state=failure
  if [[ "$forged" == true ]]; then
    reason="fork PR edits .github/ or 3000+ files: push it from a branch in this repository"
  elif [[ "$others" != 0 ]]; then
    reason="another open PR has this commit: close one, then re-run all jobs or push"
  elif ((label_count > 1)); then
    reason="more than one of patch, minor and needs-review: keep exactly one"
  elif [[ "$recorded" == minor ]] && has_label patch; then
    reason="the ABI check found a minor change: the label must be minor, not patch"
  elif [[ "${title,,}" =~ ^chore(\([^\)]+\))?!?: ]] && has_label 'minor|needs-review'; then
    reason="chore title but the ABI may break: retitle it feat, fix or change and add a fragment"
  elif [[ -n "$failed" ]]; then
    reason="pre-merge check(s) did not pass: ${failed}"
    if [[ "$recorded" == error ]]; then
      reason="${reason} (re-run, or a maintainer adds patch or minor)"
    fi
  elif [[ "$recorded" == none ]]; then
    reason="the ABI check has not run for this commit: re-run all jobs"
  elif has_label 'patch|minor' && ! has_label needs-review; then
    state=success
    reason="all pre-merge checks passed"
  elif has_label needs-review; then
    reason="labeled needs-review: a maintainer must REPLACE it with patch or minor; deleting it leaves this blocked"
  elif [[ "$recorded" == error ]]; then
    reason="the ABI check errored for this commit: re-run all jobs, or a maintainer adds patch or minor to accept it"
  else
    reason="no patch or minor label: add patch or minor"
  fi
}

require_current_run
merge_base="$(gh api "repos/${GITHUB_REPOSITORY}/compare/${base_ref}...${HEAD_SHA}" --jq '.merge_base_commit.sha[0:12]')"
read_abi_result
reconcile_labels
pick_verdict

description="ABI vs ${merge_base} #${pr}: ${recorded}; ${reason}"
output "state=${state}"
output "desc=${description:0:140}"
