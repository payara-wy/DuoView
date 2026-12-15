#!/bin/bash
# Builds build/DuoView.app. Needs only the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/DuoView.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -R Support/AppIcon.icns "$APP/Contents/Resources/"
cp "$(swift build -c release --show-bin-path)/DuoView" "$APP/Contents/MacOS/"
cp Support/Info.plist "$APP/Contents/Info.plist"
# Desktop sync stamps FinderInfo on app bundles, and codesign refuses to sign over it.
xattr -dr com.apple.FinderInfo "$APP" 2>/dev/null || true
codesign --force --sign - "$APP"
echo "Built $APP"
