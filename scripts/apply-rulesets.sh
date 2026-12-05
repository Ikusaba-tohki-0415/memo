#!/bin/bash
# Makes the repository's rulesets match .github/rulesets/*.json: each file is created, or updated in place when a
# ruleset of the same name exists. Running it twice changes nothing the second time.
#
#   scripts/apply-rulesets.sh            apply
#   scripts/apply-rulesets.sh --show B…  print, for each branch name B, the rules GitHub says apply to it
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
repo="${GATE_REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"

if [[ "${1:-}" == --show ]]; then
  shift
  for branch in "$@"; do
    echo "== $branch"
    gh api "repos/$repo/rules/branches/$branch" --jq '[.[] | {type, ruleset_id, checks: (.parameters.required_status_checks // null)}]'
  done
  exit 0
fi

for file in "$root"/.github/rulesets/*.json; do
  name="$(jq -r .name "$file")"
  id="$(gh api "repos/$repo/rulesets" --jq ".[] | select(.name == \"$name\") | .id")"
  if [[ -n "$id" ]]; then
    gh api -X PUT "repos/$repo/rulesets/$id" --input "$file" --jq '"updated \(.id) \(.name)"'
  else
    gh api -X POST "repos/$repo/rulesets" --input "$file" --jq '"created \(.id) \(.name)"'
  fi
done
