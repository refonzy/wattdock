#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ARCH="${ARCH:-$(uname -m)}"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)
OUTPUT="build/v${VERSION}"
APP="$OUTPUT/WattDock.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
ICON_TMP="$(mktemp -d)"
mkdir -p "$ICON_TMP/WattDock.iconset"
for n in 16 32 128 256 512; do
  sips -z "$n" "$n" assets/logo.png --out "$ICON_TMP/WattDock.iconset/icon_${n}x${n}.png" >/dev/null
  double=$((n*2))
  sips -z "$double" "$double" assets/logo.png --out "$ICON_TMP/WattDock.iconset/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$ICON_TMP/WattDock.iconset" -o "$APP/Contents/Resources/WattDock.icns"
rm -rf "$ICON_TMP"
cp Info.plist "$APP/Contents/"
xcrun swiftc -O -swift-version 5 -target "${ARCH}-apple-macos13.0" \
  -framework AppKit -framework SwiftUI -framework IOKit -framework UserNotifications \
  Sources/PowerMonitor.swift Sources/main.swift -o "$APP/Contents/MacOS/WattDock"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
"$APP/Contents/MacOS/WattDock" --self-test
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUTPUT/WattDock-${VERSION}-${ARCH}.zip"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/WattDock.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -ov -volname "WattDock ${VERSION}" -srcfolder "$STAGE" -format UDZO "$OUTPUT/WattDock-${VERSION}-${ARCH}.dmg"
hdiutil verify "$OUTPUT/WattDock-${VERSION}-${ARCH}.dmg" >/dev/null
printf '\nBuilt %s\n' "$OUTPUT"
