#!/bin/bash
# Builds build/DuoView-<version>.dmg with the app and a shortcut to Applications.
set -euo pipefail
cd "$(dirname "$0")"
NOTARIZE="${NOTARIZE:-0}"
NOTARY_ERR=""
if [[ "$NOTARIZE" == "1" ]]; then
  : "${NOTARY_PROFILE:?NOTARY_PROFILE is required when NOTARIZE=1}"
fi
./build.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Support/Info.plist)
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
  echo "error: invalid CFBundleShortVersionString: $VERSION" >&2
  exit 1
fi
notarize_submit() {
  local artifact="$1"
  local args=(submit "$artifact" --keychain-profile "$NOTARY_PROFILE" --wait --timeout "${NOTARY_TIMEOUT:-30m}" --output-format json)
  if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then args+=(--keychain "$NOTARY_KEYCHAIN"); fi
  local output status submission_id
  NOTARY_ERR=$(mktemp)
  if ! output=$(xcrun notarytool "${args[@]}" 2>"$NOTARY_ERR"); then
    cat "$NOTARY_ERR" >&2
    rm -f "$NOTARY_ERR"
    NOTARY_ERR=""
    printf '%s\n' "$output" >&2
    echo "error: notarytool failed for $artifact" >&2
    exit 1
  fi
  if [[ -s "$NOTARY_ERR" ]]; then
    cat "$NOTARY_ERR" >&2
  fi
  rm -f "$NOTARY_ERR"
  NOTARY_ERR=""
  printf '%s\n' "$output"
  status=$(printf '%s\n' "$output" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("status", ""))' 2>/dev/null || true)
  submission_id=$(printf '%s\n' "$output" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("id", ""))' 2>/dev/null || true)
  if [[ "$status" != "Accepted" ]]; then
    if [[ -n "$submission_id" ]]; then
      local log_args=(log "$submission_id" --keychain-profile "$NOTARY_PROFILE")
      if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then log_args+=(--keychain "$NOTARY_KEYCHAIN"); fi
      xcrun notarytool "${log_args[@]}" || true
    fi
    echo "error: notarization failed for $artifact (status: $status)" >&2
    exit 1
  fi
}
DMG="build/DuoView-$VERSION.dmg"
mkdir -p build
STAGE=""
TMP_OUT=""
MOUNT=""
detach_mount() {
  local target="$1"
  for _ in 1 2 3 4 5; do
    if hdiutil detach "$target" -quiet 2>/dev/null; then
      return 0
    fi
    sleep 1
  done
  hdiutil detach "$target" -force -quiet 2>/dev/null || return 1
}
cleanup() {
  if [[ -n "$MOUNT" ]]; then
    detach_mount "$MOUNT" || true
    rmdir "$MOUNT" 2>/dev/null || true
  fi
  if [[ -n "$NOTARY_ERR" ]]; then
    rm -f "$NOTARY_ERR"
  fi
  if [[ -n "$TMP_OUT" ]]; then rm -rf "$TMP_OUT"; fi
  if [[ -n "$STAGE" ]]; then rm -rf "$STAGE"; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
STAGE=$(mktemp -d)
chmod 755 "$STAGE"
TMP_OUT=$(mktemp -d "build/.pkg.XXXXXX")
TMP_DMG="$TMP_OUT/DuoView-$VERSION.dmg"
if [[ "$NOTARIZE" == "1" ]]; then
  : "${NOTARY_PROFILE:?NOTARY_PROFILE is required when NOTARIZE=1}"
  APP_ZIP="$STAGE/DuoView.zip"
  ditto --noextattr --norsrc -c -k --keepParent build/DuoView.app "$APP_ZIP"
  notarize_submit "$APP_ZIP"
  xcrun stapler staple build/DuoView.app
  xcrun stapler validate build/DuoView.app
  rm -f "$APP_ZIP"
fi
ditto --noextattr --norsrc build/DuoView.app "$STAGE/DuoView.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname DuoView -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$TMP_DMG" >/dev/null

SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  xattr -cr "$TMP_DMG"
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$TMP_DMG"
  codesign --verify --strict --verbose=2 "$TMP_DMG"
fi
if [[ "$NOTARIZE" == "1" ]]; then
  : "${NOTARY_PROFILE:?NOTARY_PROFILE is required when NOTARIZE=1}"
  notarize_submit "$TMP_DMG"
  xcrun stapler staple "$TMP_DMG"
  xcrun stapler validate "$TMP_DMG"
fi
MOUNT=$(mktemp -d)
hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT" "$TMP_DMG" >/dev/null
codesign --verify --deep --strict --verbose=2 "$MOUNT/DuoView.app"
if [[ "$NOTARIZE" == "1" ]]; then
  spctl --assess --type execute --verbose=4 "$MOUNT/DuoView.app"
  xcrun stapler validate "$MOUNT/DuoView.app"
  spctl --assess --type open --context context:primary-signature --verbose=4 "$TMP_DMG"
fi
detach_mount "$MOUNT"
rmdir "$MOUNT" 2>/dev/null || true
MOUNT=""
mv -f "$TMP_DMG" "$DMG"
echo "Packaged $DMG"
