#!/usr/bin/env bash
# Rebuilds one non-English language's data from its sources, in one command:
#   tools/fetch_language_data_intl.sh <es|fr|de|pt|te> [download dir]
# The download dir defaults to the untracked tools/.cache/intl; each source gets its own subdirectory. Downloads are
# untrusted data: they are checksummed against the pins below, then only parsed (never extracted or executed).
# Output: AereKeyboard/Resources/<locale>.kbdict, <locale>.accents.tsv, en_<lang>.homographs.tsv,
# tools/langeval/<lang>.accents-test.tsv and tools/langeval/<lang>.build-report.json, then the eval report.
# The held-out sets tools/langeval/<lang>.{dev,test}.tsv are committed; tools/make_language_eval_sets.py wrote them
# from the same downloads. Sources, licences and versions: docs/research/language-data.md.
# te is Telugu typed in English letters (docs/research/telugu.md): its own sources, output te_Latn.kbdict and
# te_Latn.letters, held-out sentences AereKeyboardTests/Fixtures/telugu-{dev,test}.tsv.
set -euo pipefail
LANG_CODE="${1:?usage: $0 <es|fr|de|pt|te> [download dir]}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="${2:-$ROOT/tools/.cache/intl}"
case "$LANG_CODE" in
  es) AOSP=es;    TAT=spa; CV=es; LOC=es_ES ;;
  fr) AOSP=fr;    TAT=fra; CV=fr; LOC=fr_FR ;;
  de) AOSP=de;    TAT=deu; CV=de; LOC=de_DE ;;
  pt) AOSP=pt_BR; TAT=por; CV=pt; LOC=pt_BR ;;
  te) AOSP=;      TAT=tel; CV=;   LOC=te_Latn ;;
  *) echo "unknown language $LANG_CODE" >&2; exit 2 ;;
esac

# Pins (fetched 2026-11-27).
AOSP_REV=127336e9f29d69607eab55982324b210279ae8c5   # platform/packages/inputmethods/LatinIME main
CV_REV=c64ab6770845318f83ef5d2cbb6d1ce7775357b2     # common-voice/common-voice main
OASST_REV=179dd21fc55192153d94adb0e0ce8f69e222bf75  # huggingface.co/datasets/OpenAssistant/oasst2
INDICTALK_REV=b12b46f60b2ef4c146e8f59da0e258e98b192cf0  # huggingface.co/datasets/LingoIITGN/IndicTalk (2026-12-29)
pin() { # sha256 pinned for a path relative to the download dir (bash 3 has no associative arrays)
  case "$1" in
    aosp/es_wordlist.combined.gz) echo 889ad52bce2933e2a30a0560b8d5a76f5334500e776a7db7c7cb3e9e79fc2652 ;;
    aosp/fr_wordlist.combined.gz) echo cc917a0a81acab0ea12089c2fb06b5c6be98c75f23a7605bfdbbeb698abfd65e ;;
    aosp/de_wordlist.combined.gz) echo 07ae553cd55f9901412065bad7617379908ed5f2a701d226ffde85a9b8ffd5c0 ;;
    aosp/pt_BR_wordlist.combined.gz) echo f9b7c2f610eacebc782c7d24e64d8ad2620b449defbac326507dfb5702c6c48b ;;
    tatoeba/spa_sentences.tsv.bz2) echo 7872d2e66debfd8e73e96cc9bca9560a32cc914aee9c820649d7d3d5e7353f48 ;;
    tatoeba/fra_sentences.tsv.bz2) echo c9e91cc5a0640db7bfc4423fadf3985db42df08dafce4983d4c6b8c2cf7a4d3d ;;
    tatoeba/deu_sentences.tsv.bz2) echo e16c57e695bfeccccb455c305d262c5cbe2aa74a5c1e1edb725d53cf907309ac ;;
    tatoeba/por_sentences.tsv.bz2) echo d79dfc10fdd0959a259e282f097ea6be59dd58d3d1fe69b1559fd8499efaab7c ;;
    commonvoice/es_sentence-collector.txt) echo 0a125f0d1cd892c5d727abb8006f5fb964ef9fe1e41bdf4afd3c4b845c47286b ;;
    commonvoice/fr_sentence-collector.txt) echo 214f3d5b0110e86e3f2018ca6971b918db8ad5cc4c5612ebab58cd0849fb0715 ;;
    commonvoice/de_sentence-collector.txt) echo de6bd33fc5742350690fa4be6197aafd9be2c6c9fe4b70b8c5c8670971acc117 ;;
    commonvoice/pt_sentence-collector.txt) echo bdabc8258ab0955aada07f75f31fae9fad8b1ca5d40899b92074610bb5aed13d ;;
    massive/amazon-massive-dataset-1.1.tar.gz) echo 4cba5faa11c71437928e17cb1b9b3d8b8e727e7ea363a3a9a8045e19c0491577 ;;
    oasst2/oasst2_ready.messages.jsonl.gz) echo a9f240c4c77aa1378364f70d37e753c07ba284e247b019d700e1947a0e5da751 ;;
    tatoeba/tel_sentences.tsv.bz2) echo 7cfa1953b97586dd163421501a2a506b8cf620ccc0644d8ebc2608f5b689cd9f ;;
    indictalk/telugu.jsonl) echo 180d738e88c536e4f1f7d1ddf8de2a7f5b38f1cd47fca2414b3469352c65c4b0 ;;
    *) echo none ;;
  esac
}
mkdir -p "$CACHE/aosp" "$CACHE/tatoeba" "$CACHE/commonvoice" "$CACHE/massive" "$CACHE/oasst2"

fetch() { # <url> <path relative to CACHE>
  local out="$CACHE/$2"
  [[ -f "$out" ]] || curl -sSfL -o "$out" "$1"
  local got; got="$(shasum -a 256 "$out" | cut -d' ' -f1)"
  if [[ "$got" != "$(pin "$2")" ]]; then
    echo "checksum mismatch for $2: $got (pinned $(pin "$2")). The source changed; re-pin deliberately." >&2
    exit 1
  fi
}

PY=(uv run --no-project --with numpy python -I)
if [[ "$LANG_CODE" == te ]]; then
  mkdir -p "$CACHE/indictalk"
  # Tatoeba's weekly export of 2026-12-26; IndicTalk's Telugu file (698 MB) at a pinned revision.
  fetch "https://downloads.tatoeba.org/exports/per_language/tel/tel_sentences.tsv.bz2" "tatoeba/tel_sentences.tsv.bz2"
  fetch "https://amazon-massive-nlu-dataset.s3.amazonaws.com/amazon-massive-dataset-1.1.tar.gz" \
    "massive/amazon-massive-dataset-1.1.tar.gz"
  fetch "https://huggingface.co/datasets/LingoIITGN/IndicTalk/resolve/$INDICTALK_REV/telugu/telugu.jsonl" \
    "indictalk/telugu.jsonl"
  cd "$ROOT"
  "${PY[@]}" tools/build_language_model_intl.py --lang te --cache "$CACHE" --report tools/langeval/te.build-report.json
  "${PY[@]}" tools/build_telugu_letters.py --cache "$CACHE" --report tools/langeval/te.letters-report.json
  "${PY[@]}" tools/eval_language_model.py --lang te AereKeyboard/Resources/te_Latn.kbdict \
    AereKeyboardTests/Fixtures/telugu-dev.tsv
  exit
fi

if [[ ! -f "$CACHE/aosp/${AOSP}_wordlist.combined.gz" ]]; then
  curl -sSf -o "$CACHE/aosp/${AOSP}.gz.b64" \
    "https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/$AOSP_REV/dictionaries/${AOSP}_wordlist.combined.gz?format=TEXT"
  base64 -D -i "$CACHE/aosp/${AOSP}.gz.b64" -o "$CACHE/aosp/${AOSP}_wordlist.combined.gz"
fi
fetch "unused" "aosp/${AOSP}_wordlist.combined.gz"
gunzip -kf "$CACHE/aosp/${AOSP}_wordlist.combined.gz"
# Tatoeba publishes a new export weekly at the same URL; the pin is the export of 2026-11-21 (the one en_US uses).
fetch "https://downloads.tatoeba.org/exports/per_language/$TAT/${TAT}_sentences.tsv.bz2" "tatoeba/${TAT}_sentences.tsv.bz2"
fetch "https://raw.githubusercontent.com/common-voice/common-voice/$CV_REV/server/data/$CV/sentence-collector.txt" \
  "commonvoice/${CV}_sentence-collector.txt"
fetch "https://amazon-massive-nlu-dataset.s3.amazonaws.com/amazon-massive-dataset-1.1.tar.gz" \
  "massive/amazon-massive-dataset-1.1.tar.gz"
fetch "https://huggingface.co/datasets/OpenAssistant/oasst2/resolve/$OASST_REV/2023-11-05_oasst2_ready.messages.jsonl.gz" \
  "oasst2/oasst2_ready.messages.jsonl.gz"

cd "$ROOT"
"${PY[@]}" tools/build_language_model_intl.py --lang "$LANG_CODE" --cache "$CACHE" \
  --report "tools/langeval/$LANG_CODE.build-report.json"
"${PY[@]}" tools/build_language_extras.py --lang "$LANG_CODE" --report "tools/langeval/$LANG_CODE.extras-report.json" >/dev/null
"${PY[@]}" tools/eval_language_model.py --lang "$LANG_CODE" "AereKeyboard/Resources/$LOC.kbdict" \
  "tools/langeval/$LANG_CODE.dev.tsv" "tools/langeval/$LANG_CODE.test.tsv"
