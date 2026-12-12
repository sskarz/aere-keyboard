#!/usr/bin/env python3
"""Generate the bundled emoji resource for the AereKeyboard extension.

Inputs (downloaded by tools/fetch_emoji_sources.sh into the untracked tools/.cache/ folder and
treated strictly as untrusted DATA: they are only parsed, never executed):

  * Unicode emoji-test.txt  (Unicode License v3)  - canonical order, groups/subgroups,
    qualification status and the emoji version (E-version) of every sequence.
  * emojibase-data en/data.json (MIT)             - CLDR labels + keywords (tags) and
    pre-joined skin-tone variants, including the multi-person tone combinations.

Output: a compact JSON file (AereKeyboard/Resources/emoji.json):

  {
    "format": 1,
    "maxEmojiVersion": 170,            # E-version * 10 (17.0 -> 170), inclusive
    "sources": {...},
    "categories": [
      {"id": "smileys", "title": "Smileys & People",
       "emoji": [[glyph, version10, "label|tag tag ...", [5 tones]?, [25 pairs]?], ...]},
      ...
    ]
  }

  * `[5 tones]` are the fully-qualified sequences for Fitzpatrick tones 1-5 (light..dark).
  * `[25 pairs]` (multi-person emoji only) are the fully-qualified sequences for
    (tone person 1, tone person 2), index = (t1 - 1) * 5 + (t2 - 1). When present, the
    5-tone list holds the same-tone variants.

Categories follow Apple's emoji keyboard (Smileys & People, Animals & Nature, Food & Drink,
Activity, Travel & Places, Objects, Symbols, Flags). Unicode groups are remapped to Apple's
tabs by subgroup (e.g. hearts -> Symbols, sky & weather -> Animals & Nature, clothing ->
Smileys & People, sports people + musical instruments -> Activity). Within a tab, emoji keep
emoji-test.txt (CLDR) order. This approximates Apple's ordering; Apple does not publish it.

Usage:
  python3 -I tools/generate_emoji_data.py \
      --emoji-test tools/.cache/emoji-test/emoji-test.txt \
      --emojibase tools/.cache/emojibase/x/package/en/data.json \
      --max-version 17.0 \
      --out AereKeyboard/Resources/emoji.json

Only the Python 3 standard library is used.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from collections import OrderedDict

SKIN_TONES = {0x1F3FB, 0x1F3FC, 0x1F3FD, 0x1F3FE, 0x1F3FF}
FE0F = 0xFE0F

# Apple tab order.
CATEGORIES = [
    ("smileys", "Smileys & People"),
    ("animals", "Animals & Nature"),
    ("food", "Food & Drink"),
    ("activity", "Activity"),
    ("travel", "Travel & Places"),
    ("objects", "Objects"),
    ("symbols", "Symbols"),
    ("flags", "Flags"),
]

# (unicode group, subgroup) -> (apple category, rank of the subgroup inside that category).
# Subgroups not listed fall back to GROUP_DEFAULT with emoji-test order.
SUBGROUP_MAP = {
    # Smileys & People
    ("Smileys & Emotion", "face-smiling"): ("smileys", 0),
    ("Smileys & Emotion", "face-affection"): ("smileys", 0),
    ("Smileys & Emotion", "face-tongue"): ("smileys", 0),
    ("Smileys & Emotion", "face-hand"): ("smileys", 0),
    ("Smileys & Emotion", "face-neutral-skeptical"): ("smileys", 0),
    ("Smileys & Emotion", "face-sleepy"): ("smileys", 0),
    ("Smileys & Emotion", "face-unwell"): ("smileys", 0),
    ("Smileys & Emotion", "face-hat"): ("smileys", 0),
    ("Smileys & Emotion", "face-glasses"): ("smileys", 0),
    ("Smileys & Emotion", "face-concerned"): ("smileys", 0),
    ("Smileys & Emotion", "face-negative"): ("smileys", 0),
    ("Smileys & Emotion", "face-costume"): ("smileys", 0),
    ("Smileys & Emotion", "cat-face"): ("smileys", 0),
    ("People & Body", "*"): ("smileys", 1),
    ("People & Body", "person-sport"): ("activity", 1),
    ("Objects", "clothing"): ("smileys", 2),
    # Animals & Nature
    ("Smileys & Emotion", "monkey-face"): ("animals", 0),
    ("Animals & Nature", "*"): ("animals", 1),
    ("Travel & Places", "sky & weather"): ("animals", 2),
    # Food & Drink
    ("Food & Drink", "*"): ("food", 0),
    # Activity
    ("Activities", "sport"): ("activity", 0),
    ("Activities", "award-medal"): ("activity", 2),
    ("Activities", "arts & crafts"): ("activity", 3),
    ("Objects", "music"): ("activity", 4),
    ("Objects", "musical-instrument"): ("activity", 5),
    ("Activities", "game"): ("activity", 6),
    ("Activities", "event"): ("objects", 6),
    # Travel & Places
    ("Travel & Places", "transport-ground"): ("travel", 0),
    ("Travel & Places", "transport-air"): ("travel", 1),
    ("Travel & Places", "transport-water"): ("travel", 2),
    ("Travel & Places", "place-map"): ("travel", 3),
    ("Travel & Places", "place-geographic"): ("travel", 4),
    ("Travel & Places", "place-building"): ("travel", 5),
    ("Travel & Places", "place-religious"): ("travel", 6),
    ("Travel & Places", "place-other"): ("travel", 7),
    ("Travel & Places", "hotel"): ("travel", 8),
    ("Travel & Places", "time"): ("objects", 2),
    # Objects
    ("Objects", "phone"): ("objects", 0),
    ("Objects", "computer"): ("objects", 1),
    ("Objects", "light & video"): ("objects", 3),
    ("Objects", "book-paper"): ("objects", 4),
    ("Objects", "money"): ("objects", 5),
    ("Objects", "mail"): ("objects", 7),
    ("Objects", "writing"): ("objects", 8),
    ("Objects", "office"): ("objects", 9),
    ("Objects", "lock"): ("objects", 10),
    ("Objects", "tool"): ("objects", 11),
    ("Objects", "science"): ("objects", 12),
    ("Objects", "medical"): ("objects", 13),
    ("Objects", "household"): ("objects", 14),
    ("Objects", "other-object"): ("objects", 15),
    ("Objects", "sound"): ("symbols", 2),
    # Symbols
    ("Smileys & Emotion", "heart"): ("symbols", 0),
    ("Smileys & Emotion", "emotion"): ("symbols", 1),
    ("Symbols", "*"): ("symbols", 3),
    # Flags
    ("Flags", "*"): ("flags", 0),
}

# Per-emoji overrides (normalized hexcode without FE0F) -> (category, rank).
EMOJI_OVERRIDES = {
    "1F48B": ("smileys", 0),   # kiss mark sits with the faces/people on iOS
    "1F4A5": ("animals", 2),   # collision
    "1F4AB": ("animals", 2),   # dizzy
    "1F4A6": ("animals", 2),   # sweat droplets
    "1F4A8": ("animals", 2),   # dashing away
    "1F573": ("objects", 15),  # hole
}

LINE_RE = re.compile(
    r"^(?P<cps>[0-9A-F ]+?)\s*;\s*(?P<status>[a-z-]+)\s*#\s*\S+\s+E(?P<ver>\d+\.\d+)\s+(?P<name>.+)$"
)


def norm_hex(cps: list[int]) -> str:
    return "-".join(f"{cp:X}" for cp in cps if cp != FE0F)


def version10(v: float) -> int:
    return int(round(float(v) * 10))


def parse_emoji_test(path: str):
    entries = []
    group = subgroup = None
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            line = raw.rstrip("\n")
            if line.startswith("# group:"):
                group = line.split(":", 1)[1].strip()
                continue
            if line.startswith("# subgroup:"):
                subgroup = line.split(":", 1)[1].strip()
                continue
            if not line or line.startswith("#"):
                continue
            m = LINE_RE.match(line)
            if not m:
                continue
            if m.group("status") != "fully-qualified":
                continue
            cps = [int(x, 16) for x in m.group("cps").split()]
            if any(cp > 0x10FFFF for cp in cps):
                continue
            entries.append({
                "cps": cps,
                "emoji": "".join(chr(cp) for cp in cps),
                "version": version10(m.group("ver")),
                "name": m.group("name").strip(),
                "group": group,
                "subgroup": subgroup,
            })
    return entries


def load_emojibase(path: str):
    with open(path, encoding="utf-8") as fh:
        data = json.load(fh)
    if not isinstance(data, list):
        raise SystemExit("emojibase data.json: expected a JSON array")
    by_hex = {}
    for item in data:
        if not isinstance(item, dict):
            continue
        hexcode = item.get("hexcode")
        if not isinstance(hexcode, str):
            continue
        by_hex[hexcode.replace("-FE0F", "")] = item
    return by_hex


KEYWORD_CLEAN_RE = re.compile(r"[^0-9a-zÀ-ɏ'&+\- ]+")


def clean_words(text: str) -> str:
    text = text.lower().replace(":", " ").replace(",", " ").replace("“", " ").replace("”", " ")
    text = KEYWORD_CLEAN_RE.sub(" ", text)
    return " ".join(text.split())


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--emoji-test", required=True)
    ap.add_argument("--emojibase", required=True, help="emojibase-data en/data.json")
    ap.add_argument("--max-version", type=float, default=17.0,
                    help="highest emoji version to include (iOS 26.4 / 27 -> 17.0)")
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    max_v = version10(args.max_version)
    tests = parse_emoji_test(args.emoji_test)
    eb = load_emojibase(args.emojibase)
    # All fully-qualified sequences by normalized hex: lets us validate emojibase skins against
    # emoji-test.txt and take the authoritative E-version from it.
    fq_by_hex = {norm_hex(e["cps"]): e for e in tests}

    buckets: dict[str, list] = {cid: [] for cid, _ in CATEGORIES}
    stats = {"base": 0, "skinned": 0, "multi": 0, "excludedNewer": 0, "missingKeywords": 0}

    for order, entry in enumerate(tests):
        if entry["group"] == "Component":
            continue
        if any(cp in SKIN_TONES for cp in entry["cps"]):
            continue  # tone variants are attached to their base below
        if entry["version"] > max_v:
            stats["excludedNewer"] += 1
            continue
        key = norm_hex(entry["cps"])
        cat = EMOJI_OVERRIDES.get(key) or SUBGROUP_MAP.get((entry["group"], entry["subgroup"])) \
            or SUBGROUP_MAP.get((entry["group"], "*"))
        if cat is None:
            raise SystemExit(f"no Apple category for {entry['group']} / {entry['subgroup']}")
        cat_id, rank = cat

        info = eb.get(key) or {}
        label = info.get("label") if isinstance(info.get("label"), str) else entry["name"]
        tags = [t for t in info.get("tags", []) if isinstance(t, str)]
        if not tags:
            stats["missingKeywords"] += 1
        label_words = clean_words(label)
        name_words = clean_words(entry["name"])
        kw = []
        for word in " ".join([name_words] + [clean_words(t) for t in tags]).split():
            if word not in kw and word not in label_words.split():
                kw.append(word)
        keywords = label_words + "|" + " ".join(kw)

        row = [entry["emoji"], entry["version"], keywords]

        tones: dict[int, str] = {}
        pairs: dict[tuple[int, int], str] = {}
        for skin in info.get("skins", []) or []:
            if not isinstance(skin, dict):
                continue
            shex = skin.get("hexcode")
            if not isinstance(shex, str):
                continue
            fq = fq_by_hex.get(shex.replace("-FE0F", ""))
            if fq is None or fq["version"] > max_v:
                continue
            tone = skin.get("tone")
            if isinstance(tone, int) and 1 <= tone <= 5:
                tones[tone] = fq["emoji"]
            elif isinstance(tone, list) and len(tone) == 2 and all(isinstance(t, int) and 1 <= t <= 5 for t in tone):
                pairs[(tone[0], tone[1])] = fq["emoji"]

        if len(tones) == 5:
            row.append([tones[t] for t in range(1, 6)])
            stats["skinned"] += 1
            if pairs:
                for t in range(1, 6):
                    pairs.setdefault((t, t), tones[t])
                if len(pairs) == 25:
                    row.append([pairs[(a, b)] for a in range(1, 6) for b in range(1, 6)])
                    stats["multi"] += 1

        buckets[cat_id].append((rank, order, row))
        stats["base"] += 1

    categories = []
    for cid, title in CATEGORIES:
        rows = [r for _, _, r in sorted(buckets[cid], key=lambda x: (x[0], x[1]))]
        categories.append({"id": cid, "title": title, "emoji": rows})

    out = OrderedDict()
    out["format"] = 1
    out["maxEmojiVersion"] = max_v
    out["sources"] = {
        "emojiTest": "Unicode emoji-test.txt (Unicode License v3)",
        "emojibase": "emojibase-data en/data.json (MIT), CLDR keywords",
    }
    out["categories"] = categories
    with open(args.out, "w", encoding="utf-8") as fh:
        json.dump(out, fh, ensure_ascii=False, separators=(",", ":"))
        fh.write("\n")

    counts = ", ".join(f"{c['id']}={len(c['emoji'])}" for c in categories)
    print(f"wrote {args.out}: {stats['base']} emoji ({counts}); skin-tone bases={stats['skinned']}, "
          f"multi-person={stats['multi']}, excluded newer than E{args.max_version}={stats['excludedNewer']}, "
          f"without CLDR tags={stats['missingKeywords']}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
