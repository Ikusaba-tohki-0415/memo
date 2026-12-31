#!/bin/bash
# Install the verified Swift toolchain for cloud checks after the idle monitor is ready.
set -euo pipefail
umask 077
trap 'echo "memo: swift" >&2' ERR
exec 9>"$HOME/.memo-setup.lock"
flock -w 480 9
tmp=$(mktemp -d "$HOME/.memo-swift.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
if [[ ! -x "$HOME/.memo-swift-6.3.3/usr/bin/swiftc" ]]; then
  [[ $(uname -m) == x86_64 ]]
  archive=swift-6.3.3-RELEASE-ubuntu24.04.tar.gz
  curl -fsSL --retry 2 --max-time 240 -o "$tmp/$archive" "https://download.swift.org/swift-6.3.3-release/ubuntu2404/swift-6.3.3-RELEASE/$archive"
  (cd "$tmp" && echo "da8272a5fddccd65b1529ed0e52e04526e2eadd4237d58d6220efeb973c6cd19  $archive" | sha256sum -c - >&2)
  mkdir "$tmp/swift"
  tar xzf "$tmp/$archive" -C "$tmp/swift" --strip-components=1
  mv "$tmp/swift" "$HOME/.memo-swift-6.3.3"
fi
export PATH="$HOME/.memo-swift-6.3.3/usr/bin:$PATH"
for tool in swift swiftc; do
  if [[ ! -e "$HOME/.local/bin/$tool" && ! -L "$HOME/.local/bin/$tool" ]]; then
    ln -s "$HOME/.memo-swift-6.3.3/usr/bin/$tool" "$HOME/.local/bin/$tool"
  fi
done
swiftc --version >&2
