#!/bin/bash
# Which contact names does iOS give the keyboard (the supplementary lexicon), with which capitals, and how soon after a contact is
# added? Adds made-up contacts to a simulator and looks at the lexicon (SupplementaryLexiconTests) and at the keyboard's bar
# (ContactNamesLiveTests).
#
#   scripts/check-contact-names.sh <udid> <derivedDataPath>
#
# Use a simulator of your own, prepared with scripts/prepare-sim.sh (build-for-testing is in the derived data then). It keeps
# the made-up contacts: delete the simulator afterwards.
set -euo pipefail
cd "$(dirname "$0")/.."
UDID="${1:?usage: scripts/check-contact-names.sh <udid> <derivedDataPath>}"
DD="${2:?usage: scripts/check-contact-names.sh <udid> <derivedDataPath>}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

card() { # <file> <first> <last> [nickname] [company]
  {
    printf 'BEGIN:VCARD\r\nVERSION:3.0\r\nN:%s;%s;;;\r\nFN:%s %s\r\n' "$3" "$2" "$2" "$3"
    if [[ -n "${4:-}" ]]; then printf 'NICKNAME:%s\r\n' "$4"; fi
    if [[ -n "${5:-}" ]]; then printf 'ORG:%s\r\n' "$5"; fi
    printf 'END:VCARD\r\n'
  } >> "$1"
}
report() { # <label> <name pairs>
  echo "== $1, $(( $(date +%s) - ADDED )) s after adding"
  env TEST_RUNNER_CONTACT_NAMES_REPORT=1 xcodebuild test-without-building -project Aere.xcodeproj -scheme Aere \
    -destination "id=$UDID" -derivedDataPath "$DD" -only-testing:AereKeyboardTests/SupplementaryLexiconTests 2>&1 \
    | grep -E '^LEXICON|error:|TEST EXECUTE' || true
  env TEST_RUNNER_CONTACT_NAMES="$2" xcodebuild test-without-building -project Aere.xcodeproj -scheme Aere \
    -destination "id=$UDID" -derivedDataPath "$DD" -only-testing:AereKeyboardUITests/ContactNamesLiveTests 2>&1 \
    | grep -E '^CONTACT NAME|error:|TEST EXECUTE' || true
}

# Plain, capitals inside, accents, lower case, all capitals, a double name, a nickname, a company.
FEW="$WORK/few.vcf"
card "$FEW" Quillon Brindlemarsh
card "$FEW" Zorvane McKendrow
card "$FEW" Íñaliz Vantreeké
card "$FEW" plorvin wexcombe
card "$FEW" GRUNDAX TOLVERIK
card "$FEW" Anne-Marit "O'Hanrallan"
card "$FEW" Xandrel Quistofer Snorbit Glimmerforge
PAIRS="quillo=Quillon,brindl=Brindlemarsh,zorva=Zorvane,mckendr=McKendrow,plorv=plorvin,wexco=wexcombe,grund=GRUNDAX,tolve=TOLVERIK,xandr=Xandrel,quisto=Quistofer,snorb=Snorbit,glimme=Glimmerforge"
ADDED=$(date +%s)
echo "== before any contact"; report "before" "$PAIRS"
xcrun simctl addmedia "$UDID" "$FEW"
ADDED=$(date +%s)
report "seven contacts" "$PAIRS"
report "seven contacts again" "$PAIRS"

# A long address book: does iOS give all of it?
MANY="$WORK/many.vcf"
for a in Bra Cor Dal Fen Gri Hol Jor Kel Lun Mor; do
  for b in and ell ick ond ump art esk ift olm urn; do
    for c in ano bert cott dine ery ford gan hild ison kin; do card "$MANY" "$a$b$c" "Z$b$c$(echo "$a" | tr 'A-Z' 'a-z')"; done
  done
done
xcrun simctl addmedia "$UDID" "$MANY"
ADDED=$(date +%s)
report "1,007 contacts" "$PAIRS"
sleep 60
report "1,007 contacts, a minute later" "$PAIRS"
