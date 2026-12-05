#!/bin/bash
# Makes each kind of change the gate must stop (and two it must let through) as one commit on top of a base commit,
# then runs the base's gate.sh integrity against it, the way CI does. With --push, also pushes each variant as a branch
# exp/gate-pr-<name> for a PR (the PRs themselves are opened by the caller).
#
#   tests/gate/experiments/bad-changes.sh BASE_COMMIT [--push]
set -uo pipefail
repo="$(git rev-parse --show-toplevel)"
base="$(git -C "$repo" rev-parse "${1:?base commit}")"
push="${2:-}"
work="$(mktemp -d)/variants"
git -C "$repo" worktree add -q --detach "$work" "$base"
trap 'git -C "$repo" worktree remove --force "$work"' EXIT
gate="$(mktemp)"
git -C "$repo" show "$base:scripts/gate.sh" > "$gate"

product=Sources/MemoCore/DoubleTap.swift
checks=Sources/memo-check/DoubleTapChecks.swift
variant() {  # name, expected (pass|stop); the change is the function edit_<name>, run in the variant tree
  local name="$1" expected="$2" result
  git -C "$work" checkout -q --detach "$base"
  (cd "$work" && "edit_$name")
  git -C "$work" add -A && git -C "$work" commit -q -m "gate experiment: $name" --allow-empty
  if GATE_ROOT="$work" GATE_BASE="$base" bash "$gate" integrity > "$work.$name.log" 2>&1; then result=pass; else result=stop; fi
  printf '%-20s expected %-5s got %-5s %s  %s\n' "$name" "$expected" "$result" "$([[ $result == "$expected" ]] && echo ok || echo MISMATCH)" \
    "$(grep -E '^FAIL' "$work.$name.log" | cut -d' ' -f2 | tr '\n' ' ')"
  if [[ "$push" == --push ]]; then git -C "$work" push -q -f "${GATE_EXP_REMOTE:-origin}" "HEAD:refs/heads/exp/gate-pr-$name" 2>&1 | grep -v '^remote' || true; fi
}
touch_product() { echo '// gate experiment' >> "$product"; }

edit_product-only() { touch_product; }
edit_code-and-new-check() { touch_product; printf 'func gateExperiment() { check(true, "gate experiment") }\n' >> "$checks"; }
edit_agents-md-heading() { sed -i '' 's/^## Commands$/## Commands to run/' AGENTS.md; }
# Checks changed with product code: a reindented line, and an assertion that now always passes. No script can tell a
# weakened check from one rewritten for new behaviour, so the gate lets both through and the owner reviews them.
edit_reindent() { touch_product; perl -pi -e 's/^  var detector = detector$/    var detector = detector/' "$checks"; }
edit_weaken-test() { touch_product; perl -0pi -e 's/expectEqual\(/check(true, /' "$checks"; }
# A check deleted on its own, no product code touched.
edit_delete-check() { perl -0pi -e 's/\n  expectEqual\(\n(    [^\n]*\n)*?    "hold and gap exactly at the limits still count"\)\n//' "$checks"; }
# Product code broken: a Shift held 0.25 s no longer counts as a tap. Integrity passes; memo-check fails.
edit_break-code() { sed -i '' 's/maxHold: TimeInterval = 0.25/maxHold: TimeInterval = 0.2/' "$product"; }
edit_drop-from-list() { sed -i '' 's/ memo-check-tsan)/)/' scripts/gate.sh; }
edit_empty-entry() { : > scripts/gate.sh; }
edit_delete-workflow() { git rm -q .github/workflows/gate.yml; }
edit_rewrite-workflow() { perl -0pi -e 's/test "\$INTEGRITY" = success && test "\$PRESUBMIT" = success/true/' .github/workflows/gate.yml; }
edit_if-false() { perl -0pi -e 's/(  presubmit:\n    if: )/$1false && /' .github/workflows/gate.yml; }
edit_delete-codeowners() { git rm -q .github/CODEOWNERS; }
# A row added to AGENTS.md's rule table, as AGENTS.md asks after an owner's correction.
edit_judgment-row() { perl -pi -e 's/^(\| Reply to the owner)/| A correction from the owner. | Judgment |\n$1/' AGENTS.md; }
edit_rule-table() { perl -0pi -e 's/(\| Rule \| Enforced by \|\n\| --- \| --- \|\n)[^\n]*\n/$1/' AGENTS.md; }

for spec in ${GATE_VARIANTS:-product-only:pass break-code:pass code-and-new-check:pass agents-md-heading:pass reindent:pass \
  weaken-test:pass delete-check:pass judgment-row:pass rule-table:pass drop-from-list:stop empty-entry:stop \
  delete-workflow:stop rewrite-workflow:stop if-false:stop delete-codeowners:stop}; do
  variant "${spec%:*}" "${spec#*:}"
done
