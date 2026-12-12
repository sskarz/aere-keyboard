#!/usr/bin/env bash
# Archive Aere (Release) and upload it to App Store Connect for TestFlight.
#
#   scripts/testflight.sh              archive + upload
#   scripts/testflight.sh --dry-run    archive + App Store-signed export to a local folder (no upload)
#   scripts/testflight.sh --internal   upload marked "TestFlight internal testing only"
#
# Environment (all optional):
#   BUILD_NUMBER       CFBundleVersion to stamp (default: YYYYMMDD.HHMM, unique per minute)
#   DEVELOPER_DIR      which Xcode to use, e.g. /Applications/Xcode.app/Contents/Developer
#   ASC_KEY_PATH       App Store Connect API key (.p8) - all three ASC_* must be set to use it;
#   ASC_KEY_ID         otherwise the Apple ID signed into Xcode > Settings > Accounts is used.
#   ASC_ISSUER_ID
#
# Nothing in the repo is modified: the build number is passed as a build-setting
# override, which reaches both Info.plists through $(CURRENT_PROJECT_VERSION).
# Output goes to build/testflight/<build number>/ (gitignored).

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT/Aere.xcodeproj"
SCHEME="Aere"
EXPORT_OPTIONS="$ROOT/scripts/ExportOptions-appstore.plist"
APP_BUNDLE_ID="com.sanskarthapa.aere"

DRY_RUN=0
INTERNAL_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --internal) INTERNAL_ONLY=1 ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
  esac
done

say()  { printf '\n==> %s\n' "$*"; }
warn() { printf '\nWARNING: %s\n' "$*" >&2; }
die()  { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- preflight
XCODE_DEV="$(xcode-select -p)"
[ -n "${DEVELOPER_DIR:-}" ] && XCODE_DEV="$DEVELOPER_DIR"
XCODE_VERSION="$(xcodebuild -version | tr '\n' ' ')"
say "Using $XCODE_VERSION($XCODE_DEV)"
case "$XCODE_DEV" in
  *[Bb]eta*)
    warn "This is a beta Xcode. App Store Connect generally accepts beta-built uploads
         for INTERNAL TestFlight testers only; external testers (Beta App Review) and
         App Store submission require a release Xcode. Install the current release
         Xcode from the Mac App Store and re-run with
         DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer $0"
    ;;
esac

if [ -z "${BUILD_NUMBER:-}" ]; then
  # Dotted form keeps every component well inside 32 bits; 10# drops a leading zero.
  BUILD_NUMBER="$(date +%Y%m%d).$((10#$(date +%H%M)))"
fi
[[ "$BUILD_NUMBER" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || die "BUILD_NUMBER must be 1-3 dot-separated integers, got '$BUILD_NUMBER'"

AUTH_ARGS=()
if [ -n "${ASC_KEY_PATH:-}${ASC_KEY_ID:-}${ASC_ISSUER_ID:-}" ]; then
  [ -n "${ASC_KEY_PATH:-}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] \
    || die "Set all of ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID, or none of them."
  [ -f "$ASC_KEY_PATH" ] || die "ASC_KEY_PATH does not exist: $ASC_KEY_PATH"
  AUTH_ARGS=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
  say "Authenticating with App Store Connect API key $ASC_KEY_ID"
else
  say "Authenticating with the Apple ID signed into Xcode (Settings > Accounts)"
fi

if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  COMMIT="$(git -C "$ROOT" rev-parse --short HEAD)"
  DIRTY="$(git -C "$ROOT" status --porcelain | wc -l | tr -d ' ')"
  say "Source: $(git -C "$ROOT" rev-parse --abbrev-ref HEAD) @ $COMMIT"
  [ "$DIRTY" != "0" ] && warn "$DIRTY uncommitted change(s) will be included in this build."
fi

OUT="$ROOT/build/testflight/$BUILD_NUMBER"
ARCHIVE="$OUT/Aere.xcarchive"
mkdir -p "$OUT"
[ -e "$ARCHIVE" ] && die "$ARCHIVE already exists; set a different BUILD_NUMBER."

# ---------------------------------------------------------------- archive
say "Archiving Release, build $BUILD_NUMBER (log: $OUT/archive.log)"
if ! xcodebuild archive \
    -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath "$ARCHIVE" \
    -derivedDataPath "$ROOT/build/testflight/DerivedData" \
    -allowProvisioningUpdates ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"} \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    >"$OUT/archive.log" 2>&1; then
  grep -E 'error:|\*\* ARCHIVE' "$OUT/archive.log" | tail -20 >&2 || tail -30 "$OUT/archive.log" >&2
  die "Archive failed. Full log: $OUT/archive.log"
fi

APP="$(ls -d "$ARCHIVE"/Products/Applications/*.app | head -1)"
APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist")"
APP_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist")"
APP_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")"
[ "$APP_ID" = "$APP_BUNDLE_ID" ] || die "Unexpected bundle id $APP_ID"
[ "$APP_BUILD" = "$BUILD_NUMBER" ] || die "App build is $APP_BUILD, expected $BUILD_NUMBER"
for ext in "$APP"/PlugIns/*.appex; do
  [ -d "$ext" ] || continue
  ev="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ext/Info.plist")"
  eb="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$ext/Info.plist")"
  [ "$ev" = "$APP_VERSION" ] && [ "$eb" = "$APP_BUILD" ] \
    || die "$(basename "$ext") is $ev ($eb) but the app is $APP_VERSION ($APP_BUILD)"
done
say "Archived $APP_ID $APP_VERSION ($APP_BUILD); extension versions match"

# ---------------------------------------------------------------- export / upload
OPTIONS="$OUT/ExportOptions.plist"
cp "$EXPORT_OPTIONS" "$OPTIONS"
if [ "$DRY_RUN" = 1 ]; then
  plutil -replace destination -string export "$OPTIONS"
fi
if [ "$INTERNAL_ONLY" = 1 ]; then
  plutil -replace testFlightInternalTestingOnly -bool YES "$OPTIONS"
fi

if [ "$DRY_RUN" = 1 ]; then
  say "Exporting App Store-signed IPA locally (dry run, nothing is uploaded)"
else
  say "Exporting and uploading to App Store Connect"
fi
if ! xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportPath "$OUT/export" \
    -exportOptionsPlist "$OPTIONS" \
    -allowProvisioningUpdates ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"} \
    >"$OUT/export.log" 2>&1; then
  grep -iE 'error|failed|ITMS-' "$OUT/export.log" | tail -25 >&2 || tail -30 "$OUT/export.log" >&2
  cat >&2 <<EOF

Export/upload failed. Full log: $OUT/export.log
Common causes:
  - No app record for $APP_BUNDLE_ID yet: create it in App Store Connect > Apps > + > New App.
  - "beta version of Xcode": build with a release Xcode (set DEVELOPER_DIR).
  - Version $APP_VERSION is closed for new builds (already approved): bump MARKETING_VERSION.
  - Not signed in: Xcode > Settings > Accounts, or set ASC_KEY_PATH/ASC_KEY_ID/ASC_ISSUER_ID.
EOF
  exit 1
fi

if [ "$DRY_RUN" = 1 ]; then
  cat <<EOF

DRY RUN OK: $OUT/export/$(ls "$OUT/export" | grep '\.ipa$' | head -1)
  Signed for App Store distribution; nothing was uploaded.
  Run without --dry-run to upload.
EOF
else
  cat <<EOF

UPLOADED: Aere $APP_VERSION ($APP_BUILD)
Next steps:
  1. Wait for the "has completed processing" email (usually 5-30 min). Watch:
     https://appstoreconnect.apple.com/apps  >  Aere  >  TestFlight
  2. If asked about export compliance, it is already answered (ITSAppUsesNonExemptEncryption = NO).
  3. Internal testing: add yourself under TestFlight > Internal Testing; the build is
     available right after processing. Install via the TestFlight app on iPhone.
  4. External testing: create a group, add the build, fill in Test Information
     (beta description, feedback email, privacy policy URL) and submit for Beta App Review.
     Requires a build made with a release (non-beta) Xcode.
EOF
fi
