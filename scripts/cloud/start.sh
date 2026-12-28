#!/bin/bash
# Prepare the dedicated Boat machine and start its T3 server.
set -euo pipefail
umask 077
step=lock
trap 'echo "memo: $step" >&2' ERR
repo=$1
base=$2
port=$3
version=$4
check=$5
cd "$HOME"
exec 9>.memo-setup.lock
flock -w 480 9
mkdir -p .local/bin
export PATH="$HOME/.local/bin:$PATH"
tmp=$(mktemp -d "$HOME/.memo-setup.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT

step=clone
if [[ ! -e memo ]]; then
  if [[ -z "$base" ]]; then
    base=$(git ls-remote --exit-code "$repo" HEAD | cut -f1)
  fi
  git clone -q -- "$repo" "$tmp/memo"
  [[ $(git -C "$tmp/memo" rev-parse HEAD) == "$base" ]]
  mv "$tmp/memo" memo
fi
cd memo
[[ $(git remote get-url origin) == "$repo" ]]
git remote set-url --push origin /dev/null
git config --get user.name >/dev/null || git config user.name 'MEMO on Boat'
git config --get user.email >/dev/null || git config user.email memo@boat.invalid
if [[ ! -e t3.json ]] && ! git ls-files --error-unmatch t3.json >/dev/null 2>&1; then
  grep -Fxq '/t3.json' .git/info/exclude || printf '\n/t3.json\n' >> .git/info/exclude
  cat > "$tmp/t3.json" <<'JSON'
{"defaultThreadEnvMode":"worktree","scripts":[{"name":"テスト","icon":"test","command":"memo-check-cloud"}]}
JSON
  mv "$tmp/t3.json" t3.json
fi
printf '%s' "$check" | base64 -d > "$tmp/check"
chmod 700 "$tmp/check"
mv "$tmp/check" "$HOME/.local/bin/memo-check-cloud"

step=t3
runtime="$HOME/.t3/runtime/versions/$version"
t3="$runtime/t3"
if [[ ! -x "$t3" ]]; then
  [[ $(uname -m) == x86_64 ]]
  archive="t3-$version-linux-x64.tar.gz"
  curl -fsSL --retry 2 --max-time 180 -o "$tmp/$archive" \
    "https://github.com/pingdotgg/t3code/releases/download/v$version/$archive"
  (cd "$tmp" && echo "f0e117ca1fd9319a6161db432f99db7f51ef26d59e1efdb5dd3001eab97f75b2  $archive" | sha256sum -c - >&2)
  mkdir -p "$tmp/runtime" "$(dirname "$runtime")"
  tar xzf "$tmp/$archive" -C "$tmp/runtime" --strip-components=1
  printf '%s\n' "$version" > "$tmp/runtime/.install-complete"
  mv -T "$tmp/runtime" "$runtime"
fi
[[ $("$t3" --version) == "t3 v$version" ]]
step=server
state="$HOME/.local/state/memo-boat"
mkdir -p "$state"
printf '%s' "$7" > "$tmp/server.sh"
mv "$tmp/server.sh" "$state/server.sh"
/bin/bash "$state/server.sh" "$6" "$version" "$port" 9>&-
