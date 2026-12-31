#!/bin/bash
# Install a single idle monitor and wait for its first live T3 observation.
set -euo pipefail
umask 077
machine=$1
version=$2
minutes=$3
program=$4
port=$5
[[ $machine =~ ^bx_[a-z0-9]+$ && $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $minutes =~ ^[1-9][0-9]*$ ]]
[[ $port =~ ^[0-9]+$ && ${BOAT_ID:-} == "$machine" ]]
state="$HOME/.local/state/memo-boat"
service=memo-boat-idle.service
server=memo-boat-t3.service
mkdir -p "$state" "$HOME/.config/systemd/user"
cd "$state"
exec 9>"$HOME/.memo-setup.lock"
flock -w 60 9
tmp=$(mktemp -d .install.XXXXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
printf '%s' "$program" > "$tmp/idle.py"
/usr/bin/python3 -I "$tmp/idle.py" key "$machine" | grep -q .
cat > "$tmp/$server" <<UNIT
[Unit]
Description=Restore the MEMO T3 session on this Boat

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash -l %h/.local/state/memo-boat/server.sh $machine $version $port
StandardOutput=null
UMask=0077
Restart=on-failure
RestartSec=10

[Install]
WantedBy=default.target
UNIT
cat > "$tmp/$service" <<UNIT
[Unit]
Description=Stop this Boat after all T3 threads are idle
Wants=$server
After=$server

[Service]
WorkingDirectory=%h/memo
ExecStart=/bin/bash -lc 'exec /usr/bin/python3 -I %h/.local/state/memo-boat/idle.py watch $machine $version $minutes'
UMask=0077
Restart=always
RestartSec=10

[Install]
WantedBy=default.target
UNIT
mv "$tmp/idle.py" idle.py
mv "$tmp/$server" "$HOME/.config/systemd/user/$server"
mv "$tmp/$service" "$HOME/.config/systemd/user/$service"
systemctl --user daemon-reload
systemctl --user enable "$server" "$service"
systemctl --user restart "$service"
for attempt in {1..35}; do
  status=$(/usr/bin/python3 -I idle.py status)
  if [[ $status == *'"phase": "idle"'* || $status == *'"phase": "busy"'* ]]; then
    for name in "$server" "$service"; do
      systemctl --user is-active --quiet "$name"
      systemctl --user is-enabled --quiet "$name"
    done
    printf '%s\n' "$status"
    exit 0
  fi
  if [[ $status == *'"phase": "query-error"'* ]]; then
    break
  fi
  sleep 1
done
echo "memo: monitor" >&2
exit 1
