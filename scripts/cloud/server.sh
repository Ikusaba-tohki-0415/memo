#!/bin/bash
# Start or reuse the T3 session on MEMO's own Boat and check its project.
set -euo pipefail
umask 077
trap 'echo "memo: server" >&2' ERR
[[ ${BOAT_ID:-} == "$1" ]]
version=$2
port=$3
cd "$HOME/memo"
exec 9>"$HOME/.local/state/memo-boat/server.lock"
flock -w 90 9
export PATH="$HOME/.memo-swift-6.3.3/usr/bin:$HOME/.local/bin:$PATH"
t3="$HOME/.t3/runtime/versions/$version/t3"
if ! tmux has-session -t '=memo-t3' 2>/dev/null; then
  tmux new-session -d -s memo-t3 -c "$PWD" \
    "exec '$t3' --no-browser --auto-bootstrap-project-from-cwd --host 127.0.0.1 --port $port > /dev/null 2>&1" 9>&-
fi
url=http://127.0.0.1:$port/.well-known/t3/environment
attempts=0
until curl --max-time 2 -fs "$url" >/dev/null; do
  tmux has-session -t '=memo-t3'
  (( ++attempts <= 60 ))
  sleep 1
done
trap 'echo "memo: project" >&2' ERR
if [[ $("$t3" environment name) != 'MEMO · Boat' ]]; then
  "$t3" environment name 'MEMO · Boat' >&2
fi
"$t3" thread list --project . --json >/dev/null
curl -fsS "$url"
