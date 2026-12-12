#!/usr/bin/env python3
"""Builds a TINY test kbdict (format v2 with Unicode keys, the layout of W5a's tools/build_language_model_intl.py:
header keyFlags bit 0 set, UTF-8 NFC lowercase keys with diacritics, display forms with their case) from a small
hand-written corpus, for the typing-language unit tests (AereKeyboardTests/Fixtures). Not a shipping model: a
bigram with absolute discounting, no trigrams or 4-grams, a few hundred words.

  python3 -I tools/make_kbdict_fixture.py --lang es AereKeyboardTests/Fixtures/es.corpus.txt AereKeyboardTests/Fixtures/es_fixture.kbdict

Corpus: one sentence per line (UTF-8); lines starting with # are comments; a line "@word count" adds a word with
a count (vocabulary beyond the sentences). The text is our own (written for these tests).
"""
import argparse
import collections
import math
import re
import struct
import sys
import unicodedata

LOG_SCALE = 12.0
BOW_SCALE = 12.0
TOP_NEXT = 8
DISCOUNT = 0.75
WORD_RE = re.compile(r"[^\W\d_]+(?:['’][^\W\d_]+)*'?|[.!?]+")
FR_ELISION_RE = re.compile(r"^(l|d|j|m|n|s|t|c|qu|jusqu|lorsqu|puisqu)'(.+)$", re.I)
FR_LEXICAL = {"aujourd'hui", "quelqu'un", "d'accord"}


def fold_letter(ch):
    special = {"ß": "s", "æ": "a", "œ": "o", "ø": "o"}
    if ch in special:
        return special[ch]
    d = unicodedata.normalize("NFD", ch)
    return d[0]


def q(lnp):
    return max(0, min(255, int(round(-lnp * LOG_SCALE))))


def b(lnbow):
    return max(-128, min(127, int(round(lnbow * BOW_SCALE))))


def tokens(lang, line):
    out = []
    for t in WORD_RE.findall(unicodedata.normalize("NFC", line.replace("’", "'"))):
        if t[0] in ".!?":
            out.append(None)
            continue
        if lang == "fr" and t.lower() not in FR_LEXICAL:
            m = FR_ELISION_RE.match(t)
            if m:
                cut = len(m.group(1)) + 1
                out.append(t[:cut])
                out.append(t[cut:])
                continue
        out.append(t)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", required=True)
    ap.add_argument("corpus")
    ap.add_argument("out")
    a = ap.parse_args()

    uni = collections.Counter()
    forms = collections.defaultdict(collections.Counter)
    sentences = []
    for raw in open(a.corpus, encoding="utf-8"):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("@"):
            word, count = line[1:].split()
            key = unicodedata.normalize("NFC", word).lower()
            uni[key] += int(count)
            forms[key][word] += int(count)
            continue
        sent = []
        for i, t in enumerate(tokens(a.lang, line)):
            if t is None:
                if sent:
                    sentences.append(sent)
                sent = []
                continue
            key = t.lower()
            uni[key] += 1
            # Sentence-initial capitals don't count for the display form.
            if sent or not t[0].isupper() or t.isupper():
                forms[key][t] += 1
            else:
                forms[key][t[0].lower() + t[1:]] += 0
            sent.append(key)
        if sent:
            sentences.append(sent)

    keys = sorted(uni, key=lambda k: k.encode("utf-8"))
    V = len(keys)
    idx = {k: i for i, k in enumerate(keys)}
    total = sum(uni.values()) + V
    lnuni = [math.log((uni[k] + 1) / total) for k in keys]
    uq = bytes(q(x) for x in lnuni)

    big = collections.defaultdict(collections.Counter)
    for s in sentences:
        prev = V
        for w in s:
            big[prev][idx[w]] += 1
            prev = idx[w]
    rows = []
    bows = []
    for h in range(V + 1):
        c = big.get(h, {})
        n = sum(c.values())
        if n == 0:
            rows.append([])
            bows.append(0)
            continue
        entries = []
        mass = 0.0
        for w, cnt in sorted(c.items()):
            p = max(cnt - DISCOUNT, 0.01) / n
            entries.append((w, q(math.log(p))))
            mass += math.exp(lnuni[w])
        left = DISCOUNT * len(c) / n
        bow = left / max(1e-9, 1 - mass)
        rows.append(entries)
        bows.append(b(math.log(bow)))

    # Display forms
    disp = []
    flags = bytearray(V)
    for i, k in enumerate(keys):
        best = max(forms[k].items(), key=lambda kv: (kv[1], kv[0] == k))[0] if forms[k] else k
        if best != k:
            disp.append((i, best))
            flags[i] |= 2
        if "'" in k:
            flags[i] |= 8

    def u32(xs):
        return struct.pack(f"<{len(xs)}I", *xs)

    def u16(xs):
        return struct.pack(f"<{len(xs)}H", *xs)

    key_blob = bytearray()
    key_off = [0]
    for k in keys:
        key_blob += k.encode("utf-8")
        key_off.append(len(key_blob))
    disp_blob = bytearray()
    disp_off = [0]
    for _, d in disp:
        disp_blob += d.encode("utf-8")
        disp_off.append(len(disp_blob))

    # Trie over UTF-8 bytes (BFS, children sorted by byte).
    trie = {"c": {}, "w": None}
    for i, k in enumerate(keys):
        node = trie
        for byte in k.encode("utf-8"):
            node = node["c"].setdefault(byte, {"c": {}, "w": None})
        node["w"] = i

    def best(node):
        bq = uq[node["w"]] if node["w"] is not None else 255
        for ch in node["c"].values():
            bq = min(bq, best(ch))
        node["b"] = bq
        return bq

    sys.setrecursionlimit(10000)
    best(trie)
    nodes = [(0, trie)]
    queue = collections.deque([trie])
    first = {}
    while queue:
        node = queue.popleft()
        kids = sorted(node["c"].items())
        first[id(node)] = len(nodes) if kids else 0
        for ch, kid in kids:
            nodes.append((ch, kid))
            queue.append(kid)
    trie_blob = bytearray()
    for ch, node in nodes:
        wid = node["w"] if node["w"] is not None else 0xFFFF
        trie_blob += struct.pack("<II", first[id(node)] | (len(node["c"]) << 24), ch | (node["b"] << 8) | (wid << 16))

    bo, bi, bqs = [0], [], bytearray()
    to, ti = [0], []
    for h in range(V + 1):
        for w, qq in rows[h]:
            bi.append(w)
            bqs.append(qq)
        bo.append(len(bi))
        top = sorted(rows[h], key=lambda e: e[1])[:TOP_NEXT]
        ti += [w for w, _ in top]
        to.append(len(ti))

    buckets = [[] for _ in range(26 * 26)]
    for i, k in enumerate(keys):
        letters = [fold_letter(c) for c in k if c not in "'-"]
        letters = [c for c in letters if "a" <= c <= "z"]
        if not letters:
            continue
        buckets[(ord(letters[0]) - 97) * 26 + ord(letters[-1]) - 97].append((len(letters), uq[i], i))
    so, si, sl = [0], [], bytearray()
    for bk in buckets:
        for ln, _, i in sorted(bk):
            si.append(i)
            sl.append(min(ln, 255))
        so.append(len(si))

    sections = [u32(key_off), bytes(key_blob), uq, bytes(flags), u16([i for i, _ in disp]), u32(disp_off),
                bytes(disp_blob), bytes(trie_blob), u32(bo), u16(bi), bytes(bqs), u32(to), u16(ti),
                b"", u32([0]), b"", b"", u32(so), u16(si), bytes(sl), uq, bytes((x & 0xFF) for x in bows), b"",
                b"", u32([0]), b"", b"", b""]
    assert len(sections) == 28
    header_size = 48
    offset = (header_size + 8 * 28 + 7) & ~7
    table, body = [], bytearray()
    for s in sections:
        pad = ((offset + 7) & ~7) - offset
        body += b"\0" * pad
        offset += pad
        table.append((offset, len(s)))
        body += s
        offset += len(s)
    header = b"KBLM" + struct.pack("<IIIffIIIIfI", 2, V, 28, LOG_SCALE, math.log(0.4), V, len(nodes), 0, 0, BOW_SCALE, 1)
    out = bytearray(header)
    for off, ln in table:
        out += struct.pack("<II", off, ln)
    out += b"\0" * (((header_size + 8 * 28 + 7) & ~7) - len(out))
    out += body
    open(a.out, "wb").write(out)
    print(f"{a.out}: {V} words, {len(bi)} bigrams, {len(out)} bytes", file=sys.stderr)


if __name__ == "__main__":
    main()
