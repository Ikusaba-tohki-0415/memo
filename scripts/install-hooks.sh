#!/bin/bash
# Installs the repository's pre-push hook into the hooks folder every worktree of this clone shares, so a push from any
# worktree runs scripts/gate.sh, and a push from a branch that has no gate is refused instead of passing unchecked.
#
# It copies .githooks/pre-push rather than pointing core.hooksPath at .githooks: a relative core.hooksPath is read in
# each worktree's own tree, so a worktree on a branch made before the gate has no hook at all and pushes unchecked
# (measured on 2026-11-26). Run it again after .githooks/pre-push changes.
set -euo pipefail
root="$(git rev-parse --show-toplevel)"
hooks="$(cd "$(git rev-parse --git-common-dir)" && pwd)/hooks"
git config --unset core.hooksPath 2> /dev/null || true
mkdir -p "$hooks"
cp "$root/.githooks/pre-push" "$hooks/pre-push"
chmod +x "$hooks/pre-push"
echo "installed $hooks/pre-push, shared by every worktree of this clone"
