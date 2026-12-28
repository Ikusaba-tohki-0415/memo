#!/bin/bash
# Store the Mac's tracked changes on a private branch without changing any active checkout.
set -euo pipefail
umask 077
cd "$HOME/memo"
file=$1
base=$2
tree=$3
branch=$4
if ! git cat-file -e "$base^{commit}" 2>/dev/null; then
  git fetch -q origin
fi
git merge-base --is-ancestor "$base" origin/HEAD
ref=refs/heads/$branch
if git show-ref --verify --quiet "$ref"; then
  [[ $(git rev-parse "$ref^{tree}") == "$tree" && $(git rev-parse "$ref^") == "$base" ]]
else
  export GIT_INDEX_FILE="$file.index"
  trap 'rm -f "$GIT_INDEX_FILE"' EXIT
  git read-tree "$base"
  git apply --cached --whitespace=nowarn "$file"
  [[ $(git write-tree) == "$tree" ]]
  commit=$(git commit-tree "$tree" -p "$base" -m "Start MEMO work from the Mac snapshot")
  git update-ref "$ref" "$commit" ""
fi
git rev-parse "$ref^{tree}"
