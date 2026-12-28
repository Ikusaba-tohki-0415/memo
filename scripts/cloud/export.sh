#!/bin/bash
# Reject credential paths in either direction and export a T3 worktree without changing it.
set -euo pipefail
umask 077
check_paths() {
  local path
  shopt -s nocasematch
  while IFS= read -r -d '' path; do
    case "/$path" in
      */.ssh/*|*/.aws/*|*/.env|*/.env.*|*/.netrc|*/.npmrc|*/.pypirc|*/id_rsa|*/id_ecdsa|*/id_ed25519|*/credentials|*/credentials.json|*.p12|*.pfx|*.key|*.pem|*.tfstate*)
        echo 'Credential-like file in the change. No export.' >&2
        exit 1
        ;;
    esac
  done
}
if [[ $1 == --check ]]; then
  check_paths
  exit
fi

cd "$1"
[[ $(git rev-parse --path-format=absolute --git-common-dir) == "$HOME/memo/.git" ]]
[[ $(git symbolic-ref --short HEAD) == "$2" ]]
dir=$(mktemp -d /tmp/memo-export.XXXXXXXXXX)
trap 'rm -rf "$dir"' EXIT
head=$(git rev-parse HEAD)
staged=$(git write-tree)
git log -m --format= --name-only -z --no-renames --diff-filter=AMT "$head" --not --remotes=origin > "$dir/paths"
git diff --no-renames --name-only --diff-filter=AMT -z "$head" "$staged" >> "$dir/paths"
git diff --no-renames --name-only --diff-filter=AMT -z >> "$dir/paths"
git ls-files -z --others --exclude-standard >> "$dir/paths"
check_paths < "$dir/paths"
export GIT_INDEX_FILE="$dir/index"
git read-tree "$staged"
git add -A -- .
files=$(git write-tree)
git diff --no-renames --name-only --diff-filter=AMT -z "$staged" "$files" > "$dir/paths"
check_paths < "$dir/paths"
git bundle create "$dir/history" HEAD
git diff --binary --no-ext-diff --no-textconv --no-renames "$head" "$staged" > "$dir/staged"
git diff --binary --no-ext-diff --no-textconv --no-renames "$staged" "$files" > "$dir/files"
unset GIT_INDEX_FILE
[[ $(git rev-parse HEAD) == "$head" && $(git write-tree) == "$staged" ]]
[[ $(git symbolic-ref --short HEAD) == "$2" ]]
COPYFILE_DISABLE=1 tar cf "$dir/snapshot.tar" -C "$dir" history staged files
mv "$dir/snapshot.tar" "$dir.tar"
printf '%s\n' "$dir.tar" "$head" "$staged" "$files"
