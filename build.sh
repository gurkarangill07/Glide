#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
temp="$(mktemp -d "${TMPDIR:-/tmp}/glide-build.XXXXXXXX")"
dest="${1:-../Glide.app}"
app="$temp/Glide.app"
flags=(-swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "${SWIFT_MODULE_CACHE:-$temp/cache}")
swiftc "${flags[@]}" -O -whole-module-optimization Sources/*.swift -o "$temp/Glide"
plutil -lint Info.plist
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/Info.plist"
cp Glide.icns "$app/Contents/Resources/Glide.icns"
mv -f "$temp/Glide" "$app/Contents/MacOS/Glide"
codesign --force --sign - --identifier local.glide.desktop "$app"
codesign --verify --strict --verbose=2 "$app"
if [[ "$dest" == *.zip ]]; then
  ditto -c -k --keepParent --norsrc "$app" "$dest"
else
  ditto --norsrc "$app" "$dest"
  codesign --verify --verbose=2 "$dest"
fi
echo "Built $dest"
