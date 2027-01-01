#!/bin/bash
# Builds dist/Toko.app. --universal also covers the other CPU type (needs full Xcode).
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "$(uname)" != "Darwin" ]; then
  echo "Toko.app can only be built on macOS." >&2
  exit 1
fi

arguments=(-c release)
case "${1:-}" in
  "") ;;
  --universal) arguments+=(--arch arm64 --arch x86_64) ;;
  *) echo "usage: scripts/build.sh [--universal]" >&2; exit 64 ;;
esac

swift build "${arguments[@]}"
binaries="$(swift build "${arguments[@]}" --show-bin-path)"

app="dist/Toko.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binaries/Toko" "$binaries/toko-helper" "$app/Contents/MacOS/"
scripts/version.sh plist Resources/Info.plist > "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp scripts/uninstall.sh "$app/Contents/Resources/uninstall.sh"

# A local signature is enough on the Mac that built it. Sharing the app with
# other people needs a Developer ID and notarization.
codesign --force --sign - "$app/Contents/MacOS/toko-helper"
codesign --force --sign - "$app"
echo "Built $app"
