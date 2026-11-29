#!/bin/bash
set -euo pipefail
repo_root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/Fixture.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp /usr/bin/true "$app/Contents/MacOS/Fixture"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>Fixture</string>
  <key>CFBundleIdentifier</key><string>com.winmackey.update-zip-fixture</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
echo "fixture" > "$app/Contents/Resources/marker"
ln -s marker "$app/Contents/Resources/link"
codesign --force --sign - --timestamp=none "$app" >/dev/null 2>&1
xattr -w com.winmackey.test "update archive" "$app/Contents/Resources/marker"

bash "$repo_root/scripts/package-update-zip.sh" "$app" "$work/update.zip" "$work/extracted"
bundle="$work/extracted/Fixture.app"
test -x "$bundle/Contents/MacOS/Fixture"
test "$(readlink "$bundle/Contents/Resources/link")" = marker
cmp "$app/Contents/MacOS/Fixture" "$bundle/Contents/MacOS/Fixture"
echo "update_zip_smoke: PASS (signed app with extended attributes, executable and symbolic link)"
