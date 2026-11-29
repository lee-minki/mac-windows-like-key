#!/bin/bash
# Package an existing signed app, leaving the updater-extracted copy for the
# release script's Developer ID and notarization checks.
set -euo pipefail

app=${1:?signed app path required}
destination=${2:?output ZIP path required}
extracted=${3:?fresh extraction directory required}
app_name=$(basename "$app")
package_dir=$(mktemp -d "$(cd "$(dirname "$destination")" && pwd)/.update-zip.XXXXXX")
trap 'rm -rf "$package_dir"' EXIT

# Info-ZIP preserves Unix permissions and symbolic links without materializing
# extended attributes as unsigned AppleDouble files in the bundle.
(cd "$(dirname "$app")" && /usr/bin/zip -q -X -y -r "$package_dir/update.zip" "$app_name")
mkdir "$extracted"
/usr/bin/unzip -o "$package_dir/update.zip" -d "$extracted" >/dev/null
if [ -n "$(find "$extracted" \( -name '._*' -o -name '__MACOSX' \) -print -quit)" ]; then
    echo "업데이트 ZIP에 AppleDouble 메타데이터가 포함되어 있습니다." >&2
    exit 1
fi
codesign --verify --deep --strict "$extracted/$app_name"
diff -qr "$app" "$extracted/$app_name"
mv "$package_dir/update.zip" "$destination"
