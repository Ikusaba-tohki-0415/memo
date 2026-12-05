#!/bin/bash
# Runs actionlint on .github/workflows at a pinned version. The first run downloads it into .build/tools and checks
# its SHA-256 against the value written here.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
version=1.7.12
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) platform=darwin_arm64 sum=aba9ced2dee8d27fecca3dc7feb1a7f9a52caefa1eb46f3271ea66b6e0e6953f ;;
  Darwin-x86_64) platform=darwin_amd64 sum=5b44c3bc2255115c9b69e30efc0fecdf498fdb63c5d58e17084fd5f16324c644 ;;
  Linux-x86_64) platform=linux_amd64 sum=8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8 ;;
  Linux-aarch64) platform=linux_arm64 sum=325e971b6ba9bfa504672e29be93c24981eeb1c07576d730e9f7c8805afff0c6 ;;
  *) echo "actionlint.sh: no pinned build for $(uname -s)-$(uname -m)" >&2; exit 2 ;;
esac
tools="$root/.build/tools/actionlint-$version"
if [[ ! -x "$tools/actionlint" ]]; then
  mkdir -p "$tools"
  archive="$tools/actionlint.tar.gz"
  curl -fsSL -o "$archive" "https://github.com/rhysd/actionlint/releases/download/v$version/actionlint_${version}_$platform.tar.gz"
  echo "$sum  $archive" | shasum -a 256 -c - > /dev/null || { rm -f "$archive"; echo "actionlint.sh: checksum mismatch" >&2; exit 1; }
  tar -xzf "$archive" -C "$tools" actionlint
  rm -f "$archive"
fi
cd "$root"
exec "$tools/actionlint" "$@"
