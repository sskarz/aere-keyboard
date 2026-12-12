#!/usr/bin/env bash
# Downloads the raw emoji sources into the untracked tools/.cache/ folder and regenerates
# AereKeyboard/Resources/emoji.json. The downloads are DATA only: they are parsed by
# tools/generate_emoji_data.py (Python standard library) and never executed.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="$ROOT_DIR/tools/.cache"
EMOJIBASE_VERSION="${EMOJIBASE_VERSION:-18.0.0}"
MAX_EMOJI_VERSION="${MAX_EMOJI_VERSION:-17.0}"   # iOS 26.4 / iOS 27 render Emoji 17.0

mkdir -p "$CACHE/emoji-test" "$CACHE/emojibase/x"
curl -sSfL -o "$CACHE/emoji-test/emoji-test.txt" https://unicode.org/Public/emoji/latest/emoji-test.txt
curl -sSfL -o "$CACHE/emojibase/emojibase-data-$EMOJIBASE_VERSION.tgz" \
  "https://registry.npmjs.org/emojibase-data/-/emojibase-data-$EMOJIBASE_VERSION.tgz"
tar -xzf "$CACHE/emojibase/emojibase-data-$EMOJIBASE_VERSION.tgz" -C "$CACHE/emojibase/x" \
  package/en/data.json package/LICENSE

python3 -I "$ROOT_DIR/tools/generate_emoji_data.py" \
  --emoji-test "$CACHE/emoji-test/emoji-test.txt" \
  --emojibase "$CACHE/emojibase/x/package/en/data.json" \
  --max-version "$MAX_EMOJI_VERSION" \
  --out "$ROOT_DIR/AereKeyboard/Resources/emoji.json"
