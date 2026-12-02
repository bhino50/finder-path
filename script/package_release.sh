#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
PROJECT_PATH="$ROOT_DIR/FinderPath.xcodeproj"
PBXPROJ="$PROJECT_PATH/project.pbxproj"
SCHEME="FinderPath"
CONFIGURATION="Release"
APP_NAME="FinderPath"
EXPECTED_BUNDLE_ID="io.github.bhino50.FinderPath"
EXPECTED_TEAM_ID="VJPMCBH6NX"
SIGNING_REQUIREMENT='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'

# All project configurations must agree so the artifact name cannot drift from
# the version embedded in the app bundle.
VERSION_VALUES="$(
  /usr/bin/awk -F ' = ' '
    /^[[:space:]]*MARKETING_VERSION = / {
      value = $2
      sub(/;.*/, "", value)
      gsub(/[[:space:]\"]/, "", value)
      print value
    }
  ' "$PBXPROJ" | /usr/bin/sort -u
)"
if [[ -z "$VERSION_VALUES" || "$VERSION_VALUES" == *$'\n'* ]]; then
  echo "Expected one consistent MARKETING_VERSION in $PBXPROJ; found:" >&2
  echo "${VERSION_VALUES:-<none>}" >&2
  exit 1
fi
VERSION="$VERSION_VALUES"
if [[ ! "$VERSION" =~ ^[0-9A-Za-z][0-9A-Za-z._-]*$ ]]; then
  echo "MARKETING_VERSION is not safe for an artifact filename: $VERSION" >&2
  exit 1
fi

DERIVED_DATA_PATH="$ROOT_DIR/.build/PackageDerivedData"
APP_PATH="$DERIVED_DATA_PATH/Build/Products/$CONFIGURATION/$APP_NAME.app"
DIST_DIR="$ROOT_DIR/dist"
README_SRC="$ROOT_DIR/script/dmg-install-readme.txt"
ENTITLEMENTS="$ROOT_DIR/FinderPath.entitlements"
DMG_STAGING_DIR="$ROOT_DIR/.build/dmg-staging"
VERSION_JSON="$ROOT_DIR/download-site/version.json"
DOWNLOAD_INDEX="$ROOT_DIR/download-site/index.html"
ARTIFACT_VERIFY_DIR="$ROOT_DIR/.build/artifact-verification"
ARTIFACT_VERIFY_MOUNT="$ROOT_DIR/.build/artifact-verification-mount"

NOTARY_PROFILE="${NOTARY_PROFILE:-}"
NOTARY_KEY="${NOTARY_KEY:-}"
NOTARY_KEY_ID="${NOTARY_KEY_ID:-}"
NOTARY_ISSUER="${NOTARY_ISSUER:-}"
NOTARY_ARGS=()
NOTARY_AUTH_DESCRIPTION=""

if [[ -n "$NOTARY_PROFILE" && ( -n "$NOTARY_KEY" || -n "$NOTARY_KEY_ID" || -n "$NOTARY_ISSUER" ) ]]; then
  echo "Use either NOTARY_PROFILE or NOTARY_KEY/NOTARY_KEY_ID/NOTARY_ISSUER, not both." >&2
  exit 2
fi
if [[ -n "$NOTARY_KEY" || -n "$NOTARY_KEY_ID" || -n "$NOTARY_ISSUER" ]]; then
  if [[ -z "$NOTARY_KEY" || -z "$NOTARY_KEY_ID" ]]; then
    echo "API-key notarization requires both NOTARY_KEY and NOTARY_KEY_ID." >&2
    exit 2
  fi
  if [[ ! -f "$NOTARY_KEY" ]]; then
    echo "Configured notary API key file does not exist." >&2
    exit 2
  fi
  NOTARY_ARGS=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID")
  if [[ -n "$NOTARY_ISSUER" ]]; then
    NOTARY_ARGS+=(--issuer "$NOTARY_ISSUER")
  fi
  NOTARY_AUTH_DESCRIPTION="the configured App Store Connect API key"
elif [[ -n "$NOTARY_PROFILE" ]]; then
  NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
  NOTARY_AUTH_DESCRIPTION="the configured Keychain profile"
fi

if (( ${#NOTARY_ARGS[@]} > 0 )) && [[ -z "${DEVELOPER_ID:-}" ]]; then
  echo "Notary credentials require DEVELOPER_ID; refusing to create an ambiguous artifact." >&2
  exit 2
fi

PUBLIC_RELEASE=false
PROMOTION_COMPLETE=false
if [[ -n "${DEVELOPER_ID:-}" ]] && (( ${#NOTARY_ARGS[@]} > 0 )); then
  RELEASE_KIND="public notarized"
  PUBLIC_RELEASE=true
  SIGNING_REQUIREMENT+=" and certificate leaf[subject.OU] = \"$EXPECTED_TEAM_ID\""
  DMG_PATH="$DIST_DIR/$APP_NAME-$VERSION.dmg"
  APP_ARCHIVE_PATH="$DIST_DIR/$APP_NAME-$VERSION-macOS13-notarized.zip"
elif [[ -n "${DEVELOPER_ID:-}" ]]; then
  RELEASE_KIND="Developer ID signed, unnotarized"
  DMG_PATH="$DIST_DIR/$APP_NAME-$VERSION-SIGNED-UNNOTARIZED-NOT-FOR-PUBLIC-RELEASE.dmg"
  APP_ARCHIVE_PATH="$DIST_DIR/$APP_NAME-$VERSION-SIGNED-UNNOTARIZED-NOT-FOR-PUBLIC-RELEASE.zip"
else
  RELEASE_KIND="ad-hoc local-only"
  DMG_PATH="$DIST_DIR/$APP_NAME-$VERSION-ADHOC-LOCAL-ONLY-NOT-FOR-PUBLIC-RELEASE.dmg"
  APP_ARCHIVE_PATH="$DIST_DIR/$APP_NAME-$VERSION-ADHOC-LOCAL-ONLY-NOT-FOR-PUBLIC-RELEASE.zip"
fi

# Packaging shares DerivedData and mount points across every version and mode.
# shlock rejects a live owner and recovers locks left by a dead process.
mkdir -p "$ROOT_DIR/.build" "$DIST_DIR"
PACKAGE_LOCK="$ROOT_DIR/.build/package-release.lock"
if ! /usr/bin/shlock -p "$$" -f "$PACKAGE_LOCK"; then
  echo "Another FinderPath package build owns $PACKAGE_LOCK" >&2
  exit 1
fi
trap 'rm -f "$PACKAGE_LOCK"' EXIT

# Never destroy an earlier verified artifact while rebuilding this version.
# This check precedes the cleanup trap: rejected collisions belong to the user,
# so even an early exit must leave them intact.
for artifact_path in "$DMG_PATH" "$APP_ARCHIVE_PATH"; do
  if [[ -e "$artifact_path" || -L "$artifact_path" ]]; then
    echo "Refusing to overwrite existing artifact: $artifact_path" >&2
    echo "Choose a new version or move the existing artifact before packaging." >&2
    exit 2
  fi
done

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  for developer_dir in \
    /Applications/Xcode.app/Contents/Developer \
    /Applications/Xcode-beta.app/Contents/Developer; do
    if [[ -d "$developer_dir" ]]; then
      export DEVELOPER_DIR="$developer_dir"
      break
    fi
  done
fi

# Stage both outputs on the destination volume. A failed non-public build
# must also be retryable without manually deleting half of a release.
CANDIDATE_DIR="$(mktemp -d "$DIST_DIR/.finderpath-package.XXXXXX")"
DMG_WORK_PATH="$CANDIDATE_DIR/$(basename "$DMG_PATH")"
APP_ARCHIVE_WORK_PATH="$CANDIDATE_DIR/$(basename "$APP_ARCHIVE_PATH")"
NOTARY_APP_UPLOAD="$CANDIDATE_DIR/app-upload.zip"

cleanup() {
  if /sbin/mount | /usr/bin/grep -F " on $ARTIFACT_VERIFY_MOUNT " >/dev/null 2>&1; then
    /usr/bin/hdiutil detach "$ARTIFACT_VERIFY_MOUNT" -force >/dev/null 2>&1 || true
  fi
  rm -rf "$DMG_STAGING_DIR" "$ARTIFACT_VERIFY_DIR" "$ARTIFACT_VERIFY_MOUNT"
  if [[ "$PROMOTION_COMPLETE" != true ]]; then
    if [[ "$DMG_PATH" -ef "$DMG_WORK_PATH" ]]; then rm -f "$DMG_PATH"; fi
    if [[ "$APP_ARCHIVE_PATH" -ef "$APP_ARCHIVE_WORK_PATH" ]]; then rm -f "$APP_ARCHIVE_PATH"; fi
  fi
  rm -rf "$CANDIDATE_DIR"
  rm -f "$PACKAGE_LOCK"
}
trap cleanup EXIT

verify_signed_identity() {
  local artifact_path="$1"
  local artifact_label="$2"
  local signature_details team_identifier

  /usr/bin/codesign --verify --strict -R="$SIGNING_REQUIREMENT" --verbose=2 "$artifact_path"
  signature_details="$(/usr/bin/codesign -dvvv "$artifact_path" 2>&1)"
  team_identifier="$(
    /usr/bin/printf '%s\n' "$signature_details" |
      /usr/bin/awk -F= '/^TeamIdentifier=/{print $2; exit}'
  )"
  if [[ -z "$team_identifier" || "$team_identifier" == "not set" ]]; then
    echo "$artifact_label is missing a signing team identifier." >&2
    exit 1
  fi
  if [[ "$PUBLIC_RELEASE" == true && "$team_identifier" != "$EXPECTED_TEAM_ID" ]]; then
    echo "$artifact_label must match the official release signing team." >&2
    exit 1
  fi
  if ! /usr/bin/printf '%s\n' "$signature_details" |
      /usr/bin/grep '^Authority=Developer ID Application:' >/dev/null; then
    echo "$artifact_label is not signed with a Developer ID Application certificate." >&2
    exit 1
  fi
}

verify_app_identity() {
  local app_path="$1"
  local bundle_id short_version

  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_path/Contents/Info.plist")"
  short_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_path/Contents/Info.plist")"
  if [[ "$bundle_id" != "$EXPECTED_BUNDLE_ID" ]]; then
    echo "App bundle identifier must be $EXPECTED_BUNDLE_ID; found $bundle_id." >&2
    exit 1
  fi
  if [[ "$short_version" != "$VERSION" ]]; then
    echo "App version must be $VERSION; found $short_version." >&2
    exit 1
  fi
  /usr/bin/codesign --verify --deep --strict --verbose=2 "$app_path"
  verify_signed_identity "$app_path" "App"
}

verify_public_artifact_contents() {
  rm -rf "$ARTIFACT_VERIFY_DIR" "$ARTIFACT_VERIFY_MOUNT"
  mkdir -p "$ARTIFACT_VERIFY_DIR" "$ARTIFACT_VERIFY_MOUNT"

  /usr/bin/ditto -xk "$APP_ARCHIVE_WORK_PATH" "$ARTIFACT_VERIFY_DIR"
  verify_app_identity "$ARTIFACT_VERIFY_DIR/$APP_NAME.app"
  /usr/bin/python3 "$ROOT_DIR/script/verify_release_payload.py" "$ARTIFACT_VERIFY_DIR/$APP_NAME.app" stapled "$DERIVED_DATA_PATH"
  /usr/bin/xcrun stapler validate "$ARTIFACT_VERIFY_DIR/$APP_NAME.app"
  rm -rf "$ARTIFACT_VERIFY_DIR"

  /usr/bin/hdiutil attach "$DMG_WORK_PATH" \
    -nobrowse -readonly -noautoopen \
    -mountpoint "$ARTIFACT_VERIFY_MOUNT" >/dev/null
  verify_app_identity "$ARTIFACT_VERIFY_MOUNT/$APP_NAME.app"
  /usr/bin/python3 "$ROOT_DIR/script/verify_release_payload.py" "$ARTIFACT_VERIFY_MOUNT/$APP_NAME.app" stapled "$DERIVED_DATA_PATH"
  /usr/bin/xcrun stapler validate "$ARTIFACT_VERIFY_MOUNT/$APP_NAME.app"
  /usr/bin/hdiutil detach "$ARTIFACT_VERIFY_MOUNT" >/dev/null
  rm -rf "$ARTIFACT_VERIFY_MOUNT"
}

update_public_manifest() {
  # The updater lives in its own executable file so CI can run it against
  # fixtures. Embedded as a here-document it was invisible to `bash -n`.
  # RELEASE_NOTES is read from the inherited environment, so leaving it unset
  # keeps the script's default note rather than blanking it.
  /usr/bin/python3 \
    "$ROOT_DIR/script/update_public_manifest.py" \
    "$VERSION" "$VERSION_JSON" "$DOWNLOAD_INDEX"
}

rm -rf "$DERIVED_DATA_PATH"

echo "Packaging $APP_NAME version $VERSION (from MARKETING_VERSION)"
echo "Release mode: $RELEASE_KIND"
if [[ -n "${DEVELOPER_DIR:-}" ]]; then
  echo "Xcode developer directory: $DEVELOPER_DIR"
fi

echo "Building unsigned Release app..."
/usr/bin/xcodebuild \
  -project "$PROJECT_PATH" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -destination "generic/platform=macOS" \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO \
  build
/usr/bin/python3 "$ROOT_DIR/script/verify_release_payload.py" "$APP_PATH" xcode "$DERIVED_DATA_PATH"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  echo "Signing app with the configured Developer ID..."
  /usr/bin/codesign \
    --force \
    --options runtime \
    --entitlements "$ENTITLEMENTS" \
    --sign "$DEVELOPER_ID" \
    "$APP_PATH"
else
  echo "Applying an ad-hoc app signature for local use only..."
  /usr/bin/codesign \
    --force \
    --options runtime \
    --entitlements "$ENTITLEMENTS" \
    --sign - \
    "$APP_PATH"
fi
/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP_PATH"
if [[ -n "${DEVELOPER_ID:-}" ]] && ! /usr/bin/codesign -dvv "$APP_PATH" 2>&1 | /usr/bin/grep '^Timestamp=' >/dev/null; then
  echo "Developer ID app signature is missing a trusted timestamp." >&2
  exit 1
fi
if [[ -n "${DEVELOPER_ID:-}" ]]; then
  verify_app_identity "$APP_PATH"
fi

if [[ "$PUBLIC_RELEASE" == true ]]; then
  echo "Submitting a temporary app ZIP to Apple notarization using $NOTARY_AUTH_DESCRIPTION"
  /usr/bin/ditto -c -k --norsrc --noextattr --noacl --keepParent "$APP_PATH" "$NOTARY_APP_UPLOAD"
  /usr/bin/xcrun notarytool submit "$NOTARY_APP_UPLOAD" \
    "${NOTARY_ARGS[@]}" \
    --wait
  rm -f "$NOTARY_APP_UPLOAD"

  echo "Stapling, validating, and requiring Gatekeeper acceptance for the app..."
  /usr/bin/xcrun stapler staple "$APP_PATH"
  /usr/bin/xcrun stapler validate "$APP_PATH"
  verify_app_identity "$APP_PATH"
  /usr/sbin/spctl --assess --type execute --verbose=4 "$APP_PATH"
fi
/usr/bin/ditto -c -k --norsrc --noextattr --noacl --keepParent "$APP_PATH" "$APP_ARCHIVE_WORK_PATH"

rm -rf "$DMG_STAGING_DIR"
mkdir -p "$DMG_STAGING_DIR"
/usr/bin/ditto --norsrc --noextattr --noacl "$APP_PATH" "$DMG_STAGING_DIR/$APP_NAME.app"
ln -s /Applications "$DMG_STAGING_DIR/Applications"
if [[ -f "$README_SRC" ]]; then
  /usr/bin/sed "s/<version>/$VERSION/g" \
    "$README_SRC" > "$DMG_STAGING_DIR/Install First — Read Me.txt"
fi
if [[ "$PUBLIC_RELEASE" != true ]]; then
  /usr/bin/printf '%s\n' \
    'NOT FOR PUBLIC RELEASE' \
    '' \
    "This $RELEASE_KIND build has not passed Apple notarization." \
    'Use it only for local testing. Do not upload it or point an update manifest at it.' \
    > "$DMG_STAGING_DIR/NOT FOR PUBLIC RELEASE.txt"
fi

/usr/bin/hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$DMG_STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DMG_WORK_PATH" >/dev/null
echo "Created DMG candidate: $DMG_WORK_PATH"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  echo "Signing the DMG with Developer ID..."
  /usr/bin/codesign --force --sign "$DEVELOPER_ID" "$DMG_WORK_PATH"
  /usr/bin/codesign --verify --strict --verbose=2 "$DMG_WORK_PATH"
  verify_signed_identity "$DMG_WORK_PATH" "DMG"
  if ! /usr/bin/codesign -dvv "$DMG_WORK_PATH" 2>&1 | /usr/bin/grep '^Timestamp=' >/dev/null; then
    echo "Developer ID DMG signature is missing a trusted timestamp." >&2
    exit 1
  fi
fi

if [[ "$PUBLIC_RELEASE" == true ]]; then
  echo "Submitting the DMG itself to Apple notarization using $NOTARY_AUTH_DESCRIPTION"
  /usr/bin/xcrun notarytool submit "$DMG_WORK_PATH" \
    "${NOTARY_ARGS[@]}" \
    --wait

  echo "Stapling and validating the DMG notarization ticket..."
  /usr/bin/xcrun stapler staple "$DMG_WORK_PATH"
  /usr/bin/xcrun stapler validate "$DMG_WORK_PATH"
  verify_signed_identity "$DMG_WORK_PATH" "DMG"

  echo "Requiring Gatekeeper acceptance for the DMG..."
  /usr/sbin/spctl --assess \
    --type open \
    --context context:primary-signature \
    --verbose=4 \
    "$DMG_WORK_PATH"

  echo "Verifying the exact app identity inside the final ZIP and DMG..."
  verify_public_artifact_contents

fi

# A hard link publishes each complete file without overwriting an artifact
# created since preflight. The trap rolls back only links to our candidates.
/bin/link "$DMG_WORK_PATH" "$DMG_PATH"
/bin/link "$APP_ARCHIVE_WORK_PATH" "$APP_ARCHIVE_PATH"
if [[ "$PUBLIC_RELEASE" == true ]]; then
  update_public_manifest
  PROMOTION_COMPLETE=true
  echo "Created notarized public release: $DMG_PATH"
  echo "Updated $VERSION_JSON and $DOWNLOAD_INDEX to version $VERSION"
else
  PROMOTION_COMPLETE=true
  echo "Created non-public DMG: $DMG_PATH"
  echo "Created non-public app archive: $APP_ARCHIVE_PATH"
  echo "Public manifest was not modified."
  echo "Gatekeeper acceptance is intentionally not claimed for this $RELEASE_KIND build."
fi

echo
echo "Architecture:"
/usr/bin/lipo -info "$APP_PATH/Contents/MacOS/$APP_NAME"
