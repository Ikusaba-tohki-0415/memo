#!/bin/bash
# Makes the certificate that keeps MEMO's Accessibility grant across rebuilds, once per Mac. The owner runs this;
# it is a change to the Mac's keychains, so no script runs it on its own.
#
#   scripts/make-signing-identity.sh
#
# What it does: makes a self-signed code signing certificate "MEMO Local Signing" with a new private key, and puts
# both in a keychain of their own at ~/.config/memo-signing (MEMO_SIGNING_DIR), with a random password kept beside
# it (mode 600). It does not touch the login keychain, the keychain search list, or certificate trust settings.
# scripts/sign-memo.sh then signs every build with it. After the first build signed this way, MEMO needs its
# Accessibility switch turned on once more, and from then on rebuilds keep it.
#
# Whoever can read that folder can sign a program that macOS takes for MEMO, with MEMO's Accessibility grant.
# It is as safe as the files in your home folder are. To undo: remove the folder, and MEMO's entry in Accessibility.
set -euo pipefail

dir="${MEMO_SIGNING_DIR:-$HOME/.config/memo-signing}"
keychain="$dir/memo-signing.keychain-db"
name="MEMO Local Signing"
if [[ -e "$keychain" ]]; then
  echo "already there: $keychain"
  exit 0
fi
mkdir -p "$dir"
chmod 700 "$dir"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/cert.cnf" << CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmp/key.pem" -out "$tmp/cert.pem" -days 3650 -config "$tmp/cert.cnf" 2> /dev/null
transfer="$(openssl rand -hex 16)"
openssl pkcs12 -export -legacy -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -out "$tmp/id.p12" -passout "pass:$transfer" -name "$name"

openssl rand -hex 24 > "$dir/password"
chmod 600 "$dir/password"
security create-keychain -p "$(cat "$dir/password")" "$keychain"
# No auto-lock, so a build an hour later does not stop at a password prompt.
security set-keychain-settings "$keychain"
security unlock-keychain -p "$(cat "$dir/password")" "$keychain"
security import "$tmp/id.p12" -k "$keychain" -P "$transfer" -T /usr/bin/codesign > /dev/null
# Lets codesign use the key without a prompt.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$(cat "$dir/password")" "$keychain" > /dev/null
security find-identity -p codesigning "$keychain" | grep -F "\"$name\""
echo "made $keychain"
