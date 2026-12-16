#!/bin/bash
# Builds build/DuoView.app. Needs only the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
REQUIRE_SIGNED="${REQUIRE_SIGNED:-0}"
NOTARIZE="${NOTARIZE:-0}"
if [[ "$NOTARIZE" == "1" ]]; then REQUIRE_SIGNED=1; fi
if [[ "$REQUIRE_SIGNED" == "1" && "$SIGN_IDENTITY" == "-" ]]; then
  echo "error: REQUIRE_SIGNED=1/NOTARIZE=1 requires SIGN_IDENTITY to be a Developer ID identity" >&2
  exit 1
fi
swift build -c release
APP="build/DuoView.app"
STAGE=""
TMP_APP=""
cleanup() {
  if [[ -n "$TMP_APP" ]]; then rm -rf "$TMP_APP"; fi
  if [[ -n "$STAGE" ]]; then rm -rf "$STAGE"; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
STAGE=$(mktemp -d)
STAGE_APP="$STAGE/DuoView.app"
mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources"
cp -R Support/AppIcon.icns "$STAGE_APP/Contents/Resources/"
cp LICENSE NOTICE CREDITS.md "$STAGE_APP/Contents/Resources/"
cp "$(swift build -c release --show-bin-path)/DuoView" "$STAGE_APP/Contents/MacOS/"
cp Support/Info.plist "$STAGE_APP/Contents/Info.plist"
# Desktop sync stamps FinderInfo on app bundles, and codesign refuses to sign over it.
if ! xattr -cr "$STAGE_APP"; then
  echo "error: failed to clear extended attributes on $STAGE_APP" >&2
  exit 1
fi
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "warning: Ad-hoc build is for local development only and is not Gatekeeper-distributable" >&2
  codesign --force --sign - "$STAGE_APP"
else
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$STAGE_APP"
fi
codesign --verify --deep --strict --verbose=2 "$STAGE_APP"
mkdir -p build
TMP_APP=$(mktemp -d "build/.app.XXXXXX")
mv "$STAGE_APP" "$TMP_APP/DuoView.app"
rm -rf "$APP"
mv "$TMP_APP/DuoView.app" "$APP"
rmdir "$TMP_APP"
TMP_APP=""
echo "Built $APP"
