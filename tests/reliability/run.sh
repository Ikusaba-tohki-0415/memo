#!/bin/bash
# Ask many questions through MEMO's own AskModel, GeminiClient and URLSession while a local server breaks on plan, and
# judge every one. No request leaves the machine and no key of anyone's is read.
#
#   tests/reliability/run.sh recover 1000000     every case can succeed, so every case must
#   tests/reliability/run.sh permanent 2000      every case must fail, as its plan says and no more often than allowed
#   tests/reliability/run.sh stall 200           replies that never come; over HTTP with WORKERS=3, since a host takes
#                                                six connections at once and a stall keeps one
#   tests/reliability/run.sh cancel 2000         every other question is given up on for a new conversation
#   tests/reliability/run.sh handoff 2000        every other question is given up on close to its retry, and the retry must
#                                                not be handed to URLSession once startOver has begun.
#                                                HANDOFF_WINDOW (default "900000 1050000") is
#                                                how many microseconds after the first reply startOver is called
#   tests/reliability/run.sh interrupted 160     the same, with the retry held just before its handoff until startOver
#                                                has returned, or for 200 ms when startOver cannot get in between
#   tests/reliability/run.sh entered 160         the same, with the retry held as it enters the closure GeminiClient gives
#                                                Gemini.answer, always until startOver has returned. One line that
#                                                holds it goes into the copy of GeminiClient.swift that is compiled
#   tests/reliability/run.sh only-cert-untrusted 1   one question to https://127.0.0.1 that meets one fault of plan.py's
#                                                own-host ones each time; on macOS too, as nothing has to be trusted
#
# SEED (default 1228), SHARDS (default 4) and WORKERS per shard (default 250, or 20 for cancel) can be set, and OUT, a
# folder that is not there yet (default a new one in build/reliability). BASELINE=COMMIT runs that commit's app code
# instead, one question at a time when it is older than GeminiAnswer.swift. On Linux the server speaks TLS and only the driver's own mount namespace trusts its
# certificate; on macOS, where that is not possible, and with RELIABILITY_SCHEME=http, it speaks HTTP. The only-* cases always speak TLS.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
here="$root/tests/reliability"
[[ $# == 2 ]] || { echo "usage: $0 MODE COUNT" >&2; exit 2; }
mode="$1" count="$2"
for n in "$count" "${SHARDS:-4}" "${WORKERS:-250}"; do
  [[ $n =~ ^[1-9][0-9]*$ ]] || { echo "expected positive counts" >&2; exit 2; }
done
case "$mode" in
  recover | permanent | stall) ;;
  only-cert-untrusted | only-cert-wrong-host | only-cert-expired | only-tls-close | only-tls-reset | only-tls-alert | only-tls-garbage)
    [[ "$count" == 1 && -z "${BASELINE:-}" && "${RELIABILITY_SCHEME:-https}" == https ]] || {
      echo "only-* checks one HTTPS case with MEMO's current event log" >&2; exit 2
    }
    SHARDS=1 WORKERS=1 ;;
  cancel | handoff | interrupted | entered) ((count % 8 == 0)) || { echo "$mode takes a multiple of 8 cases" >&2; exit 2; } ;;
  *) echo "no mode $mode; see the top of $0" >&2; exit 2 ;;
esac
pairs=
[[ "$mode" == cancel || "$mode" == handoff || "$mode" == interrupted || "$mode" == entered ]] && pairs=yes
[[ "$mode" == interrupted || "$mode" == entered ]] && WORKERS=1
seed="${SEED:-1228}" shards="${SHARDS:-4}" workers="${WORKERS:-${pairs:+20}}"
workers="${workers:-250}"
[[ "$shards" =~ ^[1-9][0-9]*$ && "$workers" =~ ^[1-9][0-9]*$ ]] || { echo "SHARDS and WORKERS take a number from 1" >&2; exit 2; }
umask 077
if [[ -n "${OUT:-}" ]]; then
  out=$OUT
  mkdir -p -- "$(dirname "$out")"
  mkdir -- "$out" || { echo "OUT must be new" >&2; exit 2; }
else
  mkdir -p "$root/build/reliability"
  out=$(mktemp -d "$root/build/reliability/$mode.XXXXXXXX")
fi
out=$(cd "$out" && pwd)
echo "Results in $out"
turns=1
[[ "$mode" == recover ]] && turns=4
[[ -n "$pairs" ]] && turns=2
mkdir -p "$out/src/core" "$out/src/app"

take() { # FILE TO
  if [[ -n "${BASELINE:-}" ]]; then git -C "$root" show "$BASELINE:$1" > "$2"; else cp "$root/$1" "$2"; fi
}
. "$root/tests/cloud/events.sh"
core=(Chat Gemini) app=(AskModel GeminiClient) link=() flags=(-swift-version 6 -O) scheme="${RELIABILITY_SCHEME:-https}"
for name in GeminiAnswer CancellableStart; do
  if [[ -z "${BASELINE:-}" ]] || git -C "$root" cat-file -e "$BASELINE:Sources/MemoCore/$name.swift" 2> /dev/null; then core+=("$name"); fi
done
# Before GeminiAnswer the server's address could be set for the whole process only.
[[ " ${core[*]} " == *" GeminiAnswer "* ]] || { flags+=(-D BASELINE) shards=1 workers=1; }
if [[ "$(uname -s)" == Darwin ]]; then
  app+=(APIKey)
  scheme=http
  [[ -z "$pairs" ]] || cp "$here/mac-session.swift" "$out/src/app/"
else
  # Linux keeps URLSession in a module of its own; importing it here leaves the app's files as they are.
  flags+=(-Xfrontend -import-module -Xfrontend FoundationNetworking)
  cp "$here"/linux-*.swift "$out/src/app/"
  clang -O2 -Wall -Werror -c "$here/linux-hangup.c" -o "$out/hangup.o"
  link+=("$out/hangup.o")
fi
[[ "$mode" == only-* ]] && scheme=https
export RELIABILITY_SCHEME="$scheme"
for name in "${core[@]}"; do take "Sources/MemoCore/$name.swift" "$out/src/core/$name.swift"; done
for name in "${app[@]}"; do take "Sources/Memo/$name.swift" "$out/src/app/$name.swift"; done
cp "$here/driver.swift" "$here/handoffs.swift" "$out/src/app/"
if [[ "$mode" == entered ]]; then
  client="$out/src/app/GeminiClient.swift" opening='    return await Gemini.answer {'
  [[ "$(grep -cxF "$opening" "$client")" == 1 ]] || { echo "GeminiClient.swift has no single line to hold the retry at" >&2; exit 1; }
  awk -v opening="$opening" '{ print } $0 == opening { print "      await Handoffs.shared.enter()" }' "$client" > "$client.held"
  mv "$client.held" "$client"
fi
(cd "$out/src" && sha256sum core/* app/* 2> /dev/null || shasum -a 256 core/* app/*) > "$out/sources.sha256"
swiftc "${flags[@]}" -parse-as-library -emit-library -static -emit-module -module-name MemoCore \
  -emit-module-path "$out/MemoCore.swiftmodule" -o "$out/libMemoCore.a" "$out"/src/core/*.swift
swiftc "${flags[@]}" -parse-as-library -I "$out" "${events[@]}" -L "$out" -lMemoCore -o "$out/driver" "$out"/src/app/*.swift ${link[@]+"${link[@]}"}

wrap=()
if [[ "$scheme" == https ]]; then
  "$here/make-certs.sh" "$out/certs"
  [[ "$(uname -s)" == Darwin ]] || wrap=(unshare -rm sh -c 'mount --bind "$0" /etc/ssl/certs/ca-certificates.crt && exec "$@"' "$out/certs/ca.pem")
fi

# Each shard has whole conversations. Stop this run's outstanding children when interrupted.
(( count / shards < 8 )) && shards=$((count / 8))
(( shards > 0 )) || shards=1
trap 'kill $(jobs -p) 2> /dev/null || true; wait || true' EXIT
trap 'exit 130' INT TERM HUP
launched=$SECONDS servers=()
for ((i = 0; i < shards; i++)); do
  python3 -B -I "$here/fault-server.py" "$mode" "$seed" "$out/certs" "$out/port-$i" "$out/requests-$i.tsv" &
  servers+=($!)
done
for ((i = 0; i < shards; i++)); do
  until [[ -s "$out/port-$i" ]]; do
    if ! kill -0 "${servers[i]}" 2> /dev/null || (( SECONDS - launched >= 30 )); then
      echo "fixture $i failed to listen" >&2
      exit 1
    fi
    sleep 0.1
  done
done

started=$(date -u +%Y-%m-%dT%H:%M:%SZ) began=$SECONDS drivers=() status=0
per=$((count / shards / 8 * 8))
for ((i = 0; i < shards; i++)); do
  share=$per
  ((i == shards - 1)) && share=$((count - per * (shards - 1)))
  SWIFT_BACKTRACE=enable=yes MEMO_GEMINI_KEY=reliability-key ${wrap[@]+"${wrap[@]}"} "$out/driver" $((per * i)) "$share" "$workers" "$turns" \
    "$(cat "$out/port-$i")" "$scheme" "$mode" > "$out/shown-$i.tsv" 2> "$out/progress-$i.log" &
  drivers+=($!)
done
for ((i = 0; i < shards; i++)); do
  wait "${drivers[i]}" || { echo "driver $i ended with status $?; see $out/progress-$i.log" >&2; status=1; }
done
for server in "${servers[@]}"; do
  kill -TERM "$server" && wait "$server" || status=1
done
trap - EXIT
echo "$mode: $count cases, seed $seed, $shards x $workers workers, over $scheme, started $started, took $((SECONDS - began)) s"
python3 -B -I "$here/judge.py" "$mode" "$seed" 0 "$count" "$out" || status=1
exit "$status"
