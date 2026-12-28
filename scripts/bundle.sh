#!/bin/bash
# Builds build/MEMO.app and signs it: with the local certificate when scripts/make-signing-identity.sh made one,
# else ad hoc. A rebuild signed with the certificate keeps MEMO's Accessibility grant (scripts/check-signing.sh).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
app="$root/build/MEMO.app"
cd "$root"

# The commit being built, for the event log. Only this checkout's own: a copy without .git may lie inside another one.
revision=""
if [[ -e .git ]] && revision="$(git rev-parse --verify HEAD 2> /dev/null)"; then
  [[ -z "$(git status --porcelain -- Sources 'Package.*')" ]] || revision+="-dirty"
fi

swift build -c release --product Memo
bin="$(swift build -c release --show-bin-path)/Memo"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$root/build"
cp "$bin" "$app/Contents/MacOS/MEMO"

iconset="$root/build/AppIcon.iconset"
rm -rf "$iconset"
swiftc -O "$root/scripts/make-icon.swift" -o "$root/build/make-icon"
"$root/build/make-icon" "$iconset"
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.ikusaba-tohki-0415.memo</string>
  <key>CFBundleName</key><string>MEMO</string>
  <key>CFBundleDisplayName</key><string>MEMO</string>
  <key>CFBundleExecutable</key><string>MEMO</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  ${revision:+<key>MEMORevision</key><string>$revision</string>}
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Notes stay in one local Markdown file.</string>
  <key>UTExportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>io.github.ikusaba-tohki-0415.memo.notes</string>
      <key>UTTypeDescription</key><string>MEMO notes</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict>
  </array>
  <key>NSAccessibilityUsageDescription</key><string>MEMO copies your current selection when you double-tap Shift, turns it into a note, and restores your clipboard. It also shows your notes when you press both Shift keys together.</string>
</dict>
</plist>
PLIST

"$root/scripts/sign-memo.sh" "$app"
echo "built $app"
