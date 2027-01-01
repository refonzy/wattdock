#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ARCH="${ARCH:-$(uname -m)}"
mkdir -p "build/WattDock.app/Contents/MacOS"
cp Info.plist "build/WattDock.app/Contents/"
xcrun swiftc -O -swift-version 5 -target "${ARCH}-apple-macos13.0" \
  -framework AppKit -framework SwiftUI -framework IOKit -framework UserNotifications \
  Sources/PowerMonitor.swift Sources/main.swift -o "build/WattDock.app/Contents/MacOS/WattDock"
codesign --force --sign - "build/WattDock.app"
"build/WattDock.app/Contents/MacOS/WattDock" --self-test
ditto -c -k --sequesterRsrc --keepParent "build/WattDock.app" "build/WattDock-0.1.0-${ARCH}.zip"
printf '\nBuilt build/WattDock.app and build/WattDock-0.1.0-%s.zip\n' "$ARCH"
