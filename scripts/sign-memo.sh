#!/bin/bash
# Signs a MEMO.app. macOS ties the Accessibility grant to the app's designated requirement. An ad-hoc signature's
# requirement is its cdhash, which every rebuild changes, so every rebuild loses the grant. A signature from a
# certificate has the requirement `identifier "io.github.ikusaba-tohki-0415.memo" and certificate leaf = H"..."`, which a rebuild signed
# with the same certificate still meets, so the grant stays.
#
#   scripts/sign-memo.sh path/to/MEMO.app
#
# Uses the identity "MEMO Local Signing" from the keychain that scripts/make-signing-identity.sh makes
# (MEMO_SIGNING_DIR, default ~/.config/memo-signing), or from the login keychain if the owner put it there.
# Without either, it signs ad hoc and says that the grant will not survive the next rebuild.
set -euo pipefail

app="$1"
name="MEMO Local Signing"
dir="${MEMO_SIGNING_DIR:-$HOME/.config/memo-signing}"
keychain="$dir/memo-signing.keychain-db"

identity_in() { security find-identity -p codesigning "$@" 2> /dev/null | grep -F "\"$name\"" | head -1 | awk '{print $2}' || true; }

hash="$(identity_in)"
if [[ -n "$hash" ]]; then
  codesign --sign "$hash" --force "$app"
elif [[ -f "$keychain" && -f "$dir/password" ]]; then
  security unlock-keychain -p "$(cat "$dir/password")" "$keychain"
  hash="$(identity_in "$keychain")"
  # codesign finds identities only in keychains on the search list, so the keychain joins it for this one call.
  before=()
  while IFS= read -r line; do before+=("$(echo "$line" | tr -d ' "')"); done < <(security list-keychains -d user)
  security list-keychains -d user -s "${before[@]}" "$keychain"
  status=0
  codesign --sign "$hash" --force "$app" || status=$?
  security list-keychains -d user -s "${before[@]}"
  [[ $status -eq 0 ]] || exit "$status"
else
  codesign --sign - --force "$app"
  echo "warning: signed ad hoc. macOS will forget MEMO's Accessibility grant at the next rebuild." >&2
  echo "         Run scripts/make-signing-identity.sh once to keep it." >&2
fi
codesign --verify --strict "$app"
codesign -d -r- "$app" 2>&1 | grep designated
