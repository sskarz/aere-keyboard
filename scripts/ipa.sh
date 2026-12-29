#!/usr/bin/env bash
# Build Aere (Release) as an .ipa that people sign and install themselves (docs/sideloading.md).
#
#   scripts/ipa.sh                     archive, sign ad hoc, zip, check
#   scripts/ipa.sh --check <file.ipa>  only the check, on a finished file
#
# Environment (all optional):
#   BUILD_NUMBER       CFBundleVersion to stamp (default: YYYYMMDD.HHMM, unique per minute)
#   DEVELOPER_DIR      which Xcode to use, e.g. /Applications/Xcode.app/Contents/Developer
#   JOBS               how many compile jobs at once (default: Xcode's choice)
#
# Needs no Apple account, certificate or keychain, and no network except for the Swift package. Uploads nothing.
# Output goes to build/ipa/<build number>/ (gitignored): the .ipa, its .sha256, and the dSYMs beside it.
#
# "Ad hoc" is a signature with no certificate, team or profile in it. The installing tool signs again, but AltStore
# reads the entitlements out of the signature it finds: with none it leaves App Groups off, and the app and the
# keyboard couldn't share anything.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT/Aere.xcodeproj"
SCHEME="Aere"
APP_BUNDLE_ID="com.sanskarthapa.aere"
# The entitlements every bundle must have, and nothing else (no get-task-allow, no team).
ENTITLEMENTS_JSON='{"com.apple.security.application-groups":["group.com.sanskarthapa.aere"]}'

say()  { printf '\n==> %s\n' "$*"; }
warn() { printf '\nWARNING: %s\n' "$*" >&2; }
die()  { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Info.plist" 2>/dev/null || true; }

WORK=""
trap '[ -z "$WORK" ] || rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------- check
# E-mail addresses that may be in the app. One per line, whole address:
#   sam@gmail.com   the made-up example for spoken addresses ("sam at gmail dot com")
ALLOWED_EMAILS='sam@gmail.com'

PROBLEMS=0
# Says what is wrong and in which file, never the text that matched: it could be a key, and CI logs are public.
problem() { printf '  FAIL  %s\n' "$*" >&2; PROBLEMS=$((PROBLEMS + 1)); }

# The runs of printable ASCII in a file, one per line, then those stored as UTF-16. Every byte is read, whatever kind
# of file it is.
printable() {
  LC_ALL=C tr -cs '[:print:]' '\n' <"$1"
  LC_ALL=C perl -0777 -ne 'while (/((?:[\x20-\x7e]\x00){8,})/g) { (my $s = $1) =~ tr/\0//d; print "\n$s\n" }' "$1"
}

# Whether a file is a copy of one that is in the repository, so already public. The packed word tables hold random-looking
# bytes that now and then read like an e-mail address.
is_repo_file() {
  local candidate
  while IFS= read -r candidate; do
    cmp -s "$1" "$ROOT/$candidate" && return 0
  done < <(git -C "$ROOT" ls-files -- "$(basename "$1")" "*/$(basename "$1")" 2>/dev/null)
  return 1
}

check_signature() { # <bundle or Mach-O file> <name to show>
  local info
  if ! codesign --verify --strict "$1" 2>/dev/null; then
    problem "$2: signature missing or invalid"
    return
  fi
  info="$(codesign -dvvv "$1" 2>&1)"
  grep -q '^Signature=adhoc$' <<<"$info" || problem "$2: not signed ad hoc"
  if grep -q '^Authority=' <<<"$info"; then problem "$2: a certificate is in the signature"; fi
  grep -q '^TeamIdentifier=not set$' <<<"$info" || problem "$2: a team is in the signature"
}

check_text() { # <file> <name to show>
  local file="$1" name="$2" text="$WORK/text" team
  printable "$file" >"$text"

  if LC_ALL=C grep -qF '/Users/' "$text"; then problem "$name: a path under /Users"; fi
  while IFS= read -r team; do
    if LC_ALL=C grep -qF -- "$team" "$text"; then problem "$name: the developer team id"; fi
  done <<<"$TEAMS"

  local rule label pattern
  while IFS= read -r rule; do
    label="${rule%%|*}" pattern="${rule#*|}"
    if LC_ALL=C grep -qE -- "$pattern" "$text"; then problem "$name: looks like $label"; fi
  done <<'RULES'
an App Store Connect key|AuthKey_[A-Z0-9]
a private key|BEGIN ([A-Z0-9]+ )*PRIVATE KEY
an sk- or csk- API key|(^|[^A-Za-z0-9])c?sk-[A-Za-z0-9_-]{20}
an AWS key|(^|[^A-Za-z0-9])AKIA[0-9A-Z]{16}
a GitHub token|(gh[opsur]_[A-Za-z0-9]{20}|github_pat_[A-Za-z0-9_]{20})
a Google API key|AIza[A-Za-z0-9_-]{30}
a Groq API key|gsk_[A-Za-z0-9]{20}
a Slack token|xox[a-z]-[A-Za-z0-9-]{10}
RULES

  # Two characters or more before the @: with one, the compiled code's own bytes match by chance.
  local emails
  emails="$(LC_ALL=C grep -oE '[A-Za-z0-9._%+-]{2,}@([A-Za-z0-9-]+\.)+[A-Za-z]{2,}' "$text" \
    | grep -vxF -- "$ALLOWED_EMAILS" | grep -vE '@[23]x\.png$' || true)" # AppIcon60x60@2x.png is no address
  if [ -n "$emails" ] && ! is_repo_file "$file"; then
    problem "$name: an e-mail address that isn't in ALLOWED_EMAILS (or a word table from another commit: check a file with the script of the commit it was built from)"
  fi
}

check_ipa() { # <file.ipa>
  local ipa="$1" app name bundle file version build
  [ -f "$ipa" ] || die "No such file: $ipa"
  say "Checking $(basename "$ipa")"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/aere-ipa.XXXXXX")"
  mkdir "$WORK/ipa"
  unzip -q "$ipa" -d "$WORK/ipa" || die "Not a readable .ipa: $ipa"

  TEAMS="$(sed -nE 's/^.*DEVELOPMENT_TEAM = "?([A-Z0-9]{10})"?;.*$/\1/p' "$PROJECT/project.pbxproj" | sort -u)"
  [ -n "$TEAMS" ] || die "No DEVELOPMENT_TEAM in project.pbxproj, so the check can't look for it"

  app="$WORK/ipa/Payload/Aere.app"
  [ "$(ls -A "$WORK/ipa")" = Payload ] && [ "$(ls -A "$WORK/ipa/Payload")" = Aere.app ] && [ -d "$app" ] \
    || die "The .ipa must hold Payload/Aere.app and nothing else"

  # The bundles: what they are, their versions, their entitlements.
  version="$(plist "$app" CFBundleShortVersionString)"
  build="$(plist "$app" CFBundleVersion)"
  [ -n "$version" ] && [ -n "$build" ] || problem "Aere.app: no version"
  for name in AereKeyboard AereWidgets; do
    [ -d "$app/PlugIns/$name.appex" ] || problem "$name.appex is missing"
  done
  for bundle in "$app" "$app"/PlugIns/*.appex; do
    [ -d "$bundle" ] || continue
    name="$(basename "$bundle")"
    case "$name:$(plist "$bundle" CFBundleIdentifier)" in
      "Aere.app:$APP_BUNDLE_ID" | "AereKeyboard.appex:$APP_BUNDLE_ID.keyboard" | "AereWidgets.appex:$APP_BUNDLE_ID.widgets") ;;
      *) problem "$name: unexpected bundle or bundle id" ;;
    esac
    [ "$(plist "$bundle" CFBundleShortVersionString)" = "$version" ] && [ "$(plist "$bundle" CFBundleVersion)" = "$build" ] \
      || problem "$name: its version isn't the app's, $version ($build)"
    [ "$(plist "$bundle" DTPlatformName)" = iphoneos ] || problem "$name: not built for iPhone"
    [ "$(codesign -d --entitlements - --xml "$bundle" 2>/dev/null | plutil -convert json -o - - 2>/dev/null)" = "$ENTITLEMENTS_JSON" ] \
      || problem "$name: its entitlements aren't exactly the App Group"
    check_signature "$bundle" "$name"
  done

  # Every file: nothing that doesn't belong in an app, and nothing private inside.
  while IFS= read -r file; do
    name="${file#"$WORK/ipa/Payload/"}"
    case "$(basename "$name" | tr '[:upper:]' '[:lower:]')" in
      *.mobileprovision | *.provisionprofile | *.p8 | *.p12 | *.pem | *.key | *.cer | *.certsigningrequest | .env | .env.* | *.env \
        | *.dsym | *.xcconfig | .ds_store | ._* | .git*)
        problem "$name: this kind of file must not be in the app" ;;
    esac
    if [ -L "$file" ]; then problem "$name: a link"; continue; fi
    [ -f "$file" ] || continue
    case "$(file -b "$file")" in
      *Mach-O*)
        check_signature "$file" "$name"
        [ "$(lipo -archs "$file" 2>/dev/null)" = arm64 ] || problem "$name: not arm64 only" ;;
    esac
    check_text "$file" "$name"
  done < <(find "$app" -mindepth 1)

  [ "$PROBLEMS" = 0 ] || die "$PROBLEMS problem(s) in $(basename "$ipa"). Don't publish it."
  say "OK: Aere $version ($build), signed ad hoc, nothing private found"
}

case "${1:-}" in
  "") ;;
  --check)
    [ $# = 2 ] || die "Usage: scripts/ipa.sh --check <file.ipa>"
    check_ipa "$2"
    exit 0 ;;
  -h | --help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
esac

# ---------------------------------------------------------------- preflight
say "Using $(xcodebuild -version | tr '\n' ' ')(${DEVELOPER_DIR:-$(xcode-select -p)})"

if [ -z "${BUILD_NUMBER:-}" ]; then
  # Dotted form keeps every component well inside 32 bits; 10# drops a leading zero.
  BUILD_NUMBER="$(date +%Y%m%d).$((10#$(date +%H%M)))"
fi
[[ "$BUILD_NUMBER" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || die "BUILD_NUMBER must be 1-3 dot-separated integers, got '$BUILD_NUMBER'"
[[ "${JOBS:-1}" =~ ^[0-9]+$ ]] || die "JOBS must be a number, got '$JOBS'"

if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  say "Source: $(git -C "$ROOT" rev-parse --abbrev-ref HEAD) @ $(git -C "$ROOT" rev-parse --short HEAD)"
  DIRTY="$(git -C "$ROOT" status --porcelain | wc -l | tr -d ' ')"
  [ "$DIRTY" = 0 ] || warn "$DIRTY uncommitted change(s) will be included in this build."
fi

OUT="$ROOT/build/ipa/$BUILD_NUMBER"
ARCHIVE="$OUT/Aere.xcarchive"
[ ! -e "$OUT" ] || die "$OUT already exists; set a different BUILD_NUMBER."
mkdir -p "$OUT"

# ---------------------------------------------------------------- archive
# SWIFT_UPCOMING_FEATURE_CONCISE_MAGIC_FILE: fatalError and the like put #file in the binary, which in Swift 5 is the
# source file's whole path on this Mac. This makes it "Aere/File.swift", as Swift 6 does.
say "Archiving Release, build $BUILD_NUMBER (log: $OUT/archive.log)"
if ! xcodebuild archive \
    -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath "$ARCHIVE" \
    -derivedDataPath "$ROOT/build/ipa/DerivedData" \
    -onlyUsePackageVersionsFromResolvedFile \
    ${JOBS:+-jobs "$JOBS"} \
    CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= \
    SWIFT_UPCOMING_FEATURE_CONCISE_MAGIC_FILE=YES \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    >"$OUT/archive.log" 2>&1; then
  grep -E 'error:|\*\* ARCHIVE' "$OUT/archive.log" | tail -20 >&2 || tail -30 "$OUT/archive.log" >&2
  die "Archive failed. Full log: $OUT/archive.log"
fi

# ---------------------------------------------------------------- sign and zip
mkdir "$OUT/Payload"
APP="$OUT/Payload/Aere.app"
ditto "$ARCHIVE/Products/Applications/Aere.app" "$APP"
[ ! -d "$ARCHIVE/dSYMs" ] || ditto "$ARCHIVE/dSYMs" "$OUT/dSYMs"

sign() { codesign --force --sign - --timestamp=none "$@" 2>>"$OUT/codesign.log" || die "codesign failed. Log: $OUT/codesign.log"; }

say "Signing ad hoc (no certificate)"
# From the inside out: a bundle's signature covers what is in it.
while IFS= read -r nested; do
  sign "$nested"
done < <(find "$APP" -depth \( -name '*.dylib' -o -name '*.framework' \))
for ext in "$APP"/PlugIns/*.appex; do
  name="$(basename "$ext" .appex)"
  sign --entitlements "$ROOT/$name/$name.entitlements" "$ext"
done
sign --entitlements "$ROOT/Aere/Aere.entitlements" "$APP"

APP_VERSION="$(plist "$APP" CFBundleShortVersionString)"
IPA="Aere-Keyboard-$APP_VERSION.ipa"
(cd "$OUT" && zip -qryX "$IPA" Payload && shasum -a 256 "$IPA" >"$IPA.sha256")
rm -rf "$OUT/Payload"

check_ipa "$OUT/$IPA"

cat <<EOF

BUILT: $OUT/$IPA ($(du -h "$OUT/$IPA" | cut -f1 | tr -d ' '))
  $(cat "$OUT/$IPA.sha256")
  Nothing was uploaded.
EOF
