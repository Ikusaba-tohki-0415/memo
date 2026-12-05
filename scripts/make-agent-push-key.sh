#!/bin/bash
# Gives this clone a push key for agents: a deploy key with write access. The "every branch" ruleset lets deploy keys
# through, so agents push their work branches directly, while main still takes changes only through a PR
# whose gate passed, or one the owner merges with the admin bypass. Pushes over https with the owner's token are
# refused on every branch, because a new commit has no passing gate yet.
#
# Running it twice changes nothing the second time. The key stays in ~/.config/memo-agent and never leaves this Mac
# except as the public half registered on GitHub.
set -euo pipefail
repo="${GATE_REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
dir="${MEMO_AGENT_KEY_DIR:-$HOME/.config/memo-agent}"
key="$dir/push_key"
mkdir -p "$dir" && chmod 700 "$dir"
[[ -f "$key" ]] || ssh-keygen -q -t ed25519 -N '' -C "memo agent push" -f "$key"
public="$(cut -d' ' -f1,2 "$key.pub")"
if ! gh api "repos/$repo/keys" --jq '.[].key' | grep -qxF "$public"; then
  gh api -X POST "repos/$repo/keys" -f title="memo agent push" -f key="$public" -F read_only=false --jq '"registered deploy key \(.id)"'
fi
git config remote.origin.pushurl "git@github.com:$repo.git"
git config core.sshCommand "ssh -i $key -o IdentitiesOnly=yes"
echo "pushes from every worktree of $(git rev-parse --git-common-dir) now use $key"
