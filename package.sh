#!/bin/bash
# Builds build/DuoView-<version>.dmg with the app and a shortcut to Applications.
set -euo pipefail
cd "$(dirname "$0")"
NOTARIZE="${NOTARIZE:-0}"
if [[ "$NOTARIZE" == "1" ]]; then
  : "${NOTARY_PROFILE:?NOTARY_PROFILE is required when NOTARIZE=1}"
fi
./build.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Support/Info.plist)
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
  echo "error: invalid CFBundleShortVersionString: $VERSION" >&2
  exit 1
fi
DMG="build/DuoView-$VERSION.dmg"
STAGE=$(mktemp -d)
chmod 755 "$STAGE"
MOUNT=""
cleanup() {
  if [[ -n "$MOUNT" ]]; then
    hdiutil detach "$MOUNT" -quiet 2>/dev/null \
      || hdiutil detach "$MOUNT" -force -quiet 2>/dev/null \
      || true
    rmdir "$MOUNT" 2>/dev/null || true
  fi
  rm -rf "$STAGE"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ "$NOTARIZE" == "1" ]]; then
  : "${NOTARY_PROFILE:?NOTARY_PROFILE is required when NOTARIZE=1}"
  APP_ZIP="$STAGE/DuoView.zip"
  ditto -c -k --keepParent build/DuoView.app "$APP_ZIP"
  app_args=(submit "$APP_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait --timeout "${NOTARY_TIMEOUT:-30m}")
  if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then app_args+=(--keychain "$NOTARY_KEYCHAIN"); fi
  xcrun notarytool "${app_args[@]}"
  xcrun stapler staple build/DuoView.app
  xcrun stapler validate build/DuoView.app
  rm -f "$APP_ZIP"
fi
ditto build/DuoView.app "$STAGE/DuoView.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname DuoView -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null

SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
  codesign --verify --strict --verbose=2 "$DMG"
fi
if [[ "$NOTARIZE" == "1" ]]; then
  : "${NOTARY_PROFILE:?NOTARY_PROFILE is required when NOTARIZE=1}"
  args=(submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait --timeout "${NOTARY_TIMEOUT:-30m}")
  if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then args+=(--keychain "$NOTARY_KEYCHAIN"); fi
  xcrun notarytool "${args[@]}"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
fi
MOUNT=$(mktemp -d)
hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT" "$DMG" >/dev/null
codesign --verify --deep --strict --verbose=2 "$MOUNT/DuoView.app"
if [[ "$NOTARIZE" == "1" ]]; then
  spctl --assess --type execute --verbose=4 "$MOUNT/DuoView.app"
  xcrun stapler validate "$MOUNT/DuoView.app"
  spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG"
fi
echo "Packaged $DMG"
