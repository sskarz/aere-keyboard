#!/usr/bin/env python3
"""Builds AereKeyboard/Resources/en_US.kbdict, the keyboard's compact mmap-able language model (format v2).

The model is an interpolated modified Kneser-Ney 4-gram (Chen & Goodman 1998) over conversational English, entropy
pruned (Stolcke 1998) to a size budget, written in backoff form (ARPA semantics: stored ln P for kept n-grams, ln
backoff weights for contexts) and quantised. Sentence starts are a real context token <s>.

Build-time only (never ships). Needs Python 3 with numpy (plus pyarrow for --soda and --fineweb):
  uv run --no-project --with numpy --with pyarrow python -I tools/build_language_model.py ...
Inputs are untrusted data: they are only parsed (tarballs are streamed with tarfile.extractfile, nothing is extracted
or executed). Download them into the untracked cache with tools/fetch_language_data.sh. Licences and attribution:
tools/LANGUAGE_DATA_SOURCES.md.

Inputs
  --aosp       AOSP LatinIME en_US_wordlist.combined (Apache-2.0): vocabulary and word frequencies
  --scowl      SCOWL size-70 US word list (MIT-like): vocabulary filter
  --tatoeba    Tatoeba eng_sentences.tsv.bz2 (CC BY 2.0 FR): everyday sentences
  --taskmaster Google Taskmaster TM-1/TM-2 JSON files (CC BY 4.0): spoken-style dialogue turns
  --soda       SODA train.parquet (CC BY 4.0, needs pyarrow): chat-style dialogue turns, first --soda-dialogues
  --persona-chat  Synthetic-Persona-Chat CSVs (CC BY 4.0); evaluated, not used by tools/fetch_language_data.sh
  --leipzig    Leipzig Corpora Collection tarballs: web text, filtered to short conversational sentences
  --unigram-corpus  Leipzig news tarball: word counts that calibrate the context-free word frequencies only (without
               it they are calibrated against the n-gram corpus's own counts). Leipzig is NOT used by
               tools/fetch_language_data.sh: its licence version can't be confirmed (tools/LANGUAGE_DATA_SOURCES.md)
  --fineweb    optional FineWeb parquet shard (ODC-By 1.0), conversational filter; evaluated and NOT used by
               tools/fetch_language_data.sh (it raised dev perplexity, see tools/LANGUAGE_DATA_SOURCES.md)
  --exclude    Files whose sentences must never be trained on (the typing/prediction eval corpora, test files, the
               benchmark corpus). Every training line sharing a 5-gram with, or equal to, one of their sentences is
               dropped, and the build asserts that zero overlap remains.

Binary layout (little-endian; every section starts on an 8-byte boundary). Read by LanguageModel.swift.

  Header (48 bytes)
    0  magic "KBLM"            4  version u32 (=2)       8  V (vocabulary size) u32
    12 sectionCount u32 (=28)  16 logScale f32 (q = round(-ln p * logScale))
    20 legacyBackoff f32 (a flat ln weight for callers that still do their own backoff)
    24 sentenceStartId u32 (= V, the <s> row)  28 trieNodeCount u32
    32 trigramContextCount u32 36 fourgramContextCount u32  40 bowScale f32 (b = round(ln bow * bowScale))
    44 reserved u32
  Section table: sectionCount x (offset u32, length u32), immediately after the header.

  Sections (index: contents)
    0  keyOffsets     u32[V+1]   byte offsets into keyBlob; ids sorted by key bytes (a prefix = one id range)
    1  keyBlob        lowercase ASCII keys [a-z']
    2  unigramQ       u8[V]      quantised ln P(word) as a context-free word frequency (AOSP blended with the
                                 corpus): completions, the trie bounds, swipe and "no context" scores
    3  wordFlags      u8[V]      bit0 offensive, bit1 cased display form, bit2 chat supplement, bit3 apostrophe
    4  displayIds     u16[D]     5 displayOffsets u32[D+1]   6 displayBlob UTF-8
    7  trieNodes      8 bytes/node, BFS, children contiguous and sorted by byte:
                        u32 firstChild (low 24 bits) | childCount << 24
                        u32 byte (0-7) | bestQ (8-15, min unigramQ below, 255 none) | wordId (16-31, 0xFFFF none)
    8  bigramRowOffsets u32[V+2] row r = successors of r (r = V is <s>)
    9  bigramIds      u16[]      ascending within a row          10 bigramQ u8[]   quantised ln P(w | r)
    11 topNextOffsets u32[V+2]   12 topNextIds u16[]  up to 8 most likely non-offensive successors per row under
                                 the full backoff model (stored bigrams and backed-off unigrams), best first
    13 trigramContexts u32[C3]   sorted global bigram entry indices (the context "w1 w2" is the bigram entry w1→w2)
    14 trigramRowOffsets u32[C3+1]  15 trigramIds u16[]  16 trigramQ u8[]
    17 swipeBucketOffsets u32[26*26+1]  18 swipeIds u16[]  19 swipeLengths u8[]
    20 backoffUnigramQ u8[V]     the model's order-1 distribution (KN continuation unigram), end of the chain
    21 bigramContextBow i8[V+1]  ln bow of the one-word context r (r = V is <s>)
    22 trigramContextBow i8[C3]
    23 fourgramContexts u32[C4]  sorted global trigram entry indices
    24 fourgramRowOffsets u32[C4+1]  25 fourgramIds u16[]  26 fourgramQ u8[]  27 fourgramContextBow i8[C4]

  Query (backoff): ln P(w | h3 h2 h1) = stored 4-gram if present, else bow(h3 h2 h1) + ln P(w | h2 h1); and so on
  down to ln P(w | h1) = stored bigram or bow(h1) + backoffUnigram(w). A context that isn't stored has bow 0.
"""

import argparse
import array
import bz2
import collections
import hashlib
import json
import math
import os
import re
import struct
import sys
import tarfile

import numpy as np

MAGIC = b"KBLM"
VERSION = 2
SECTION_COUNT = 28
LOG_SCALE = 12.0
BOW_SCALE = 12.0
LEGACY_BACKOFF = math.log(0.4)
ORDER = 4
MAX_VOCAB = 60000
MAX_KEY_LEN = 24
SCOWL_BYPASS_F = 140
TOP_NEXT = 8
DEFAULT_TARGET_BYTES = 15_000_000

KEY_RE = re.compile(r"^[a-z']+$")
TOKEN_RE = re.compile(r"[A-Za-z]+(?:'[A-Za-z]+)*|[.!?]+|[^\sA-Za-z]")
WORD_RE = re.compile(r"[a-z]+(?:'[a-z]+)*")
AOSP_RE = re.compile(r"^ word=(.*?),f=(\d+)(.*)$")
SENT_SPLIT_RE = re.compile(r"(?<=[.!?])[\"')\]]*\s+(?=[\"'(]?[A-Z])")
BAD_WEB_RE = re.compile(r"https?:|www\.|\.com\b|@|#|\d{3,}|[{}<>|\[\]=_*~^\\/$%&+]|\.\.\.|--")

# Small hand-curated chat/messaging supplement (our own data), as in format v1.
CHAT_SUPPLEMENT = {
    "lol": 130, "lmao": 100, "omg": 120, "btw": 110, "idk": 110, "tbh": 100, "imo": 95, "imho": 80,
    "brb": 95, "thx": 105, "pls": 105, "plz": 95, "ok": 160, "okay": 150, "yeah": 160, "yep": 120,
    "nope": 115, "haha": 125, "hahaha": 110, "hehe": 95, "gonna": 140, "wanna": 130, "gotta": 125,
    "kinda": 125, "sorta": 100, "ya": 110, "yup": 110, "nah": 115, "dunno": 100, "ugh": 105,
    "hmm": 110, "wow": 140, "yay": 115, "aww": 100, "omw": 95, "ttyl": 85, "np": 95, "ty": 100,
    "bday": 95, "selfie": 100, "emoji": 105, "app": 150, "apps": 130, "email": 165, "emails": 135,
    "texting": 120, "online": 150, "website": 140, "wifi": 115, "smartphone": 105, "iphone": 130,
    "ipad": 115, "facetime": 95, "imessage": 90, "youtube": 120, "instagram": 115, "tiktok": 105,
}
SUPPLEMENT_DISPLAY = {"iphone": "iPhone", "ipad": "iPad", "facetime": "FaceTime", "imessage": "iMessage",
                      "youtube": "YouTube", "instagram": "Instagram", "tiktok": "TikTok"}

# Tatoeba's English is dominated by a few stock names and contributor topics ("Tom" alone is in 8% of its
# sentences). They become context breaks there, so the bar doesn't learn "Tom" as a sentence start.
TATOEBA_BREAK = {"tom", "tom's", "mary", "mary's", "rima", "rima's", "layla", "layla's", "skura", "ziri", "sami",
                 "yanni", "mennad", "baya", "boston", "australia", "algeria", "algiers", "algerian", "berber",
                 "kabyle", "kabylie", "kabyles", "tamazight", "taninna", "nuja"}

# Taskmaster users address the system ("Hey assistant, ..."); that's not how people text each other.
TASKMASTER_BREAK = {"assistant"}

# Words that mark a sentence as conversational (first / second person, chat words).
PERSONAL = {"i", "i'm", "i've", "i'll", "i'd", "me", "my", "mine", "myself", "you", "you're", "you've", "you'll",
            "you'd", "your", "yours", "we", "we're", "we've", "we'll", "we'd", "us", "our", "let's", "lol", "ok",
            "okay", "thanks", "thank", "please", "hey", "hi", "yeah", "sorry"}


def log(msg):
    print(msg, file=sys.stderr, flush=True)


def quantise(lnp):
    return max(0, min(255, int(round(-lnp * LOG_SCALE))))


# ---- Vocabulary (unchanged from v1) -----------------------------------------------------------------------------

def parse_aosp(path):
    entries = []
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            m = AOSP_RE.match(line.rstrip("\n"))
            if not m:
                continue
            word, f, rest = m.group(1), int(m.group(2)), m.group(3)
            attrs = dict(kv.split("=", 1) for kv in rest.split(",") if "=" in kv)
            if attrs.get("not_a_word") == "true":
                continue
            offensive = attrs.get("possibly_offensive") == "true" or attrs.get("flags") == "offensive"
            entries.append((word, f, offensive))
    return entries


def parse_scowl(path):
    words = set()
    started = False
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            line = line.strip()
            if not started:
                started = line == "---"
                continue
            if line:
                words.add(line)
                words.add(line.lower())
    return words


def normalise_key(word):
    key = word.replace("’", "'").lower()
    if not KEY_RE.match(key) or len(key) > MAX_KEY_LEN or key.startswith("''") or "''" in key:
        return None
    if not any(c.isalpha() for c in key):
        return None
    return key


def build_vocabulary(aosp, scowl):
    by_key = {}
    for word, f, offensive in aosp:
        key = normalise_key(word)
        if key is None:
            continue
        base = word[:-2] if word.endswith("'s") else word
        in_scowl = word in scowl or word.lower() in scowl or base in scowl or base.lower() in scowl
        if not in_scowl and f < SCOWL_BYPASS_F:
            continue
        cur = by_key.get(key)
        if cur is None:
            by_key[key] = {"f": f, "display": word, "displayF": f, "offensive": offensive, "supp": False}
        else:
            cur["offensive"] = cur["offensive"] or offensive
            if f > cur["f"]:
                cur["f"] = f
            if f > cur["displayF"] or (f == cur["displayF"] and word == key):
                cur["display"], cur["displayF"] = word, f
    for key, f in CHAT_SUPPLEMENT.items():
        cur = by_key.get(key)
        display = SUPPLEMENT_DISPLAY.get(key, key)
        if cur is None:
            by_key[key] = {"f": f, "display": display, "displayF": f, "offensive": False, "supp": True}
        else:
            cur["f"] = max(cur["f"], f)
            if key in SUPPLEMENT_DISPLAY:
                cur["display"] = display
    ranked = sorted(by_key.items(), key=lambda kv: (-kv[1]["f"], kv[0]))[:MAX_VOCAB]
    keys = sorted(k for k, _ in ranked)
    return keys, dict(ranked)


# ---- Corpus sources -----------------------------------------------------------------------------------------------

def clean_text(s):
    return s.replace("’", "'").replace("‘", "'").replace("“", '"').replace("”", '"').strip()


def conversational(s):
    """Short, complete, chat-like web/news sentences: first or second person, or a question."""
    if not s or s[-1] not in ".!?\"'" or BAD_WEB_RE.search(s):
        return False
    words = WORD_RE.findall(s.lower())
    if not 3 <= len(words) <= 22:
        return False
    letters = sum(c.isalpha() for c in s)
    if letters < 0.72 * len(s):
        return False
    caps = sum(1 for t in re.findall(r"[A-Za-z]+", s)[1:] if t[0].isupper() and t != "I")
    if caps > 0.25 * len(words):
        return False
    return s.rstrip("\"'").endswith("?") or any(w in PERSONAL for w in words)


def read_tatoeba(path):
    with bz2.open(path, "rt", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 3:
                yield clean_text(parts[2])


def read_taskmaster(paths):
    for p in paths:
        with open(p, encoding="utf-8") as fh:
            dialogs = json.load(fh)
        for d in dialogs:
            for u in d.get("utterances", []):
                t = u.get("text")
                if isinstance(t, str):
                    yield clean_text(t)


def read_leipzig(path):
    with tarfile.open(path, mode="r:gz") as tar:
        member = next((m for m in tar.getmembers() if m.isfile() and m.name.endswith("-sentences.txt")), None)
        if member is None:
            raise SystemExit(f"no *-sentences.txt in {path}")
        for raw in tar.extractfile(member):
            line = raw.decode("utf-8", errors="replace")
            tab = line.find("\t")
            yield clean_text(line[tab + 1:] if tab >= 0 else line)


def read_soda(path, max_dialogues):
    """SODA (allenai/soda) train.parquet: every utterance of the first max_dialogues dialogues, split into sentences."""
    import pyarrow.parquet as pq
    pf = pq.ParquetFile(path)
    n = 0
    for batch in pf.iter_batches(columns=["dialogue"], batch_size=4096):
        for dialogue in batch.column(0).to_pylist():
            n += 1
            if n > max_dialogues:
                return
            for utt in dialogue or []:
                for s in SENT_SPLIT_RE.split(utt):
                    yield clean_text(s)


def read_persona_chat(paths):
    """Synthetic-Persona-Chat CSVs: each turn of "Best Generated Conversation", without the "User 1:" labels and
    "[name]" placeholders, split into sentences."""
    import csv
    csv.field_size_limit(10 ** 8)
    for p in paths:
        with open(p, newline="", encoding="utf-8") as fh:
            for row in csv.DictReader(fh):
                for line in (row.get("Best Generated Conversation") or "").split("\n"):
                    line = re.sub(r"\[[^\]]*\]", "", re.sub(r"^\s*User\s*\d\s*:\s*", "", line))
                    for s in SENT_SPLIT_RE.split(line):
                        yield clean_text(s)


def read_fineweb(path, max_docs):
    import pyarrow.parquet as pq
    pf = pq.ParquetFile(path)
    docs = 0
    for batch in pf.iter_batches(columns=["text"], batch_size=2048):
        for text in batch.column(0).to_pylist():
            docs += 1
            if docs > max_docs:
                return
            for para in text.split("\n"):
                for s in SENT_SPLIT_RE.split(para):
                    yield clean_text(s)


# ---- Eval-set exclusion -------------------------------------------------------------------------------------------

def eval_sentences(paths):
    """Word sequences of every sentence-like string in the eval files: Swift string literals (test files, the typing
    corpus) and JSON string values (benchmark corpora)."""
    out = set()

    def add(s):
        for part in re.split(r"[.!?\n]+", s):
            words = tuple(WORD_RE.findall(clean_text(part).lower()))
            if len(words) >= 3:
                out.add(words)
        words = tuple(WORD_RE.findall(clean_text(s).lower()))
        if len(words) >= 3:
            out.add(words)

    for p in paths:
        with open(p, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
        if p.endswith(".json"):
            def walk(v):
                if isinstance(v, str):
                    add(v)
                elif isinstance(v, list):
                    for x in v:
                        walk(x)
                elif isinstance(v, dict):
                    for x in v.values():
                        walk(x)
            walk(json.loads(text))
        else:
            for lit in re.findall(r'"((?:[^"\\\n]|\\.)*)"', text):
                add(lit.replace("\\n", "\n"))
    return out


def ngrams5(words):
    return {words[i:i + 5] for i in range(len(words) - 4)}


class Excluder:
    def __init__(self, sentences):
        self.exact = set(sentences)
        self.five = set()
        for s in sentences:
            self.five |= ngrams5(s)
        self.dropped = 0

    def overlaps(self, text):
        words = tuple(WORD_RE.findall(text.lower()))
        if words in self.exact:
            return True
        for part in re.split(r"[.!?]+", text.lower()):
            if tuple(WORD_RE.findall(part)) in self.exact:
                return True
        for i in range(len(words) - 4):
            if words[i:i + 5] in self.five:
                return True
        return False


# ---- Tokenisation -------------------------------------------------------------------------------------------------

def tokenise_into(stream, text, key_to_id, S, U, breaks=None):
    """Appends one line: <s> w ... with U for context breaks (OOV, commas, symbols) and -1 at the end. A sentence
    end inside the line starts a new <s>."""
    stream.append(S)
    last = S
    for tok in TOKEN_RE.findall(text):
        c = tok[0]
        if c.isalpha():
            low = tok.lower()
            wid = key_to_id.get(low)
            if wid is None or (breaks is not None and low in breaks):
                wid = U
            stream.append(wid)
            last = wid
        elif c in ".!?":
            if last != S:
                stream.append(S)
                last = S
        else:
            if last != U and last != S:
                stream.append(U)
                last = U
    stream.append(-1)


# ---- Kneser-Ney ---------------------------------------------------------------------------------------------------

MASK16 = np.uint64(0xFFFF)


def count_windows(tok, n, V):
    """Unique n-gram keys (first token most significant, 16 bits each) and their raw counts. The first token may be a
    word, <s> or U; the others must be words."""
    L = len(tok)
    if L < n:
        return np.zeros(0, np.uint64), np.zeros(0, np.int64)
    valid = tok[:L - n + 1] >= 0
    for k in range(1, n):
        t = tok[k:L - n + 1 + k]
        valid &= (t >= 0) & (t < V)
    idx = np.nonzero(valid)[0]
    key = np.zeros(len(idx), np.uint64)
    for k in range(n):
        key = (key << np.uint64(16)) | tok[idx + k].astype(np.uint64)
    del idx, valid
    keys, counts = np.unique(key, return_counts=True)
    return keys, counts.astype(np.int64)


def first_token(keys, n):
    return (keys >> np.uint64(16 * (n - 1))).astype(np.int64)


def suffix(keys, n):
    """Drop the first token of order-n keys."""
    return keys & np.uint64((1 << (16 * (n - 1))) - 1)


def lookup(sorted_keys, query):
    pos = np.searchsorted(sorted_keys, query)
    pos = np.minimum(pos, len(sorted_keys) - 1)
    found = sorted_keys[pos] == query
    return pos, found


def discounts(a):
    n = [int(np.count_nonzero(a == k)) for k in (1, 2, 3, 4)]
    Y = n[0] / (n[0] + 2 * n[1])
    D = [0.0, 1 - 2 * Y * n[1] / n[0], 2 - 3 * Y * n[2] / n[1], 3 - 4 * Y * n[3] / n[2]]
    return D, n


def group(keys):
    ctx = keys >> np.uint64(16)
    uctx, start, inv = np.unique(ctx, return_index=True, return_inverse=True)
    return ctx, uctx, inv


# ---- Main -----------------------------------------------------------------------------------------------------------

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--aosp", required=True)
    ap.add_argument("--scowl", required=True)
    ap.add_argument("--tatoeba")
    ap.add_argument("--taskmaster", nargs="*", default=[])
    ap.add_argument("--fineweb", nargs="*", default=[])
    ap.add_argument("--fineweb-docs", type=int, default=600000)
    ap.add_argument("--soda", help="SODA train.parquet (CC BY 4.0, needs pyarrow); evaluated, see LANGUAGE_DATA_SOURCES.md")
    ap.add_argument("--soda-dialogues", type=int, default=100000)
    ap.add_argument("--persona-chat", nargs="*", default=[], help="Synthetic-Persona-Chat CSVs (CC BY 4.0)")
    ap.add_argument("--leipzig", nargs="*", default=[])
    ap.add_argument("--unigram-corpus", help="Leipzig tarball whose word counts calibrate the context-free word "
                    "frequencies (as in format v1; keeps completions, swipe and the trie bounds where they were)")
    ap.add_argument("--exclude", nargs="*", default=[])
    ap.add_argument("--dev", nargs="*", default=[],
                    help="Swift/JSON files whose sentences are scored for perplexity (dev sets only, never locked300)")
    ap.add_argument("--target-bytes", type=int, default=DEFAULT_TARGET_BYTES)
    ap.add_argument("--repeat-tatoeba", type=int, default=1)
    ap.add_argument("--repeat-taskmaster", type=int, default=1)
    ap.add_argument("--out", required=True)
    ap.add_argument("--report", help="write build statistics (sources, hash, sizes) as JSON here")
    args = ap.parse_args()
    report = {"sources": {}}

    aosp = parse_aosp(args.aosp)
    scowl = parse_scowl(args.scowl)
    keys, info = build_vocabulary(aosp, scowl)
    V = len(keys)
    assert V < 0xFFFF - 2
    S, U = V, V + 1
    key_to_id = {k: i for i, k in enumerate(keys)}
    log(f"vocabulary: {V}")
    offensive = np.array([info[k]["offensive"] for k in keys], dtype=bool)

    # ---- Corpus ----------------------------------------------------------------------------------------------------
    excl_sentences = eval_sentences(args.exclude)
    excluder = Excluder(excl_sentences)
    log(f"eval sentences to exclude: {len(excl_sentences)} ({len(excluder.five)} 5-grams)")
    stream = array.array("i")
    corpus_hash = hashlib.sha256()
    kept_lines_for_check = []  # word tuples, re-checked at the end

    def ingest(name, lines, filt=None, breaks=None, repeat=1, dedupe=True):
        seen = set()
        n_in = n_kept = n_excl = 0
        for text in lines:
            n_in += 1
            if not text or (filt is not None and not filt(text)):
                continue
            if dedupe:
                h = hash(text)
                if h in seen:
                    continue
                seen.add(h)
            if excluder.overlaps(text):
                n_excl += 1
                continue
            n_kept += 1
            corpus_hash.update(name.encode() + b"\t" + text.encode("utf-8") + b"\n")
            kept_lines_for_check.append(" ".join(WORD_RE.findall(text.lower())))
            for _ in range(repeat):
                tokenise_into(stream, text, key_to_id, S, U, breaks)
        report["sources"][name] = {"lines_read": n_in, "lines_kept": n_kept, "lines_excluded_eval_overlap": n_excl,
                                   "repeat": repeat}
        log(f"{name}: read {n_in}, kept {n_kept}, dropped for eval overlap {n_excl}; stream {len(stream)} tokens")

    if args.tatoeba:
        ingest("tatoeba", read_tatoeba(args.tatoeba), breaks=TATOEBA_BREAK, repeat=args.repeat_tatoeba)
    if args.taskmaster:
        ingest("taskmaster", read_taskmaster(args.taskmaster), breaks=TASKMASTER_BREAK, repeat=args.repeat_taskmaster)
    if args.soda:
        ingest("soda", read_soda(args.soda, args.soda_dialogues))
    if args.persona_chat:
        ingest("synthetic-persona-chat", read_persona_chat(args.persona_chat))
    for p in args.leipzig:
        ingest(os.path.basename(p).split(".")[0], read_leipzig(p), filt=conversational)
    for p in args.fineweb:
        ingest("fineweb:" + os.path.basename(p), read_fineweb(p, args.fineweb_docs), filt=conversational)

    # Zero-overlap assertion over everything that was kept.
    for line in kept_lines_for_check:
        words = tuple(line.split())
        assert words not in excluder.exact, f"eval sentence leaked into training: {' '.join(words)}"
        for i in range(len(words) - 4):
            assert words[i:i + 5] not in excluder.five, f"eval 5-gram leaked: {' '.join(words[i:i + 5])}"
    report["eval_overlap"] = {"exact": 0, "shared_5grams": 0, "eval_sentences": len(excl_sentences)}
    report["corpus_sha256"] = corpus_hash.hexdigest()
    log(f"overlap check passed (0 exact, 0 shared 5-grams); filtered corpus sha256 {corpus_hash.hexdigest()}")
    del kept_lines_for_check

    tok = np.frombuffer(stream, dtype=np.int32).astype(np.int64)
    del stream
    n_words_tokens = int(np.count_nonzero((tok >= 0) & (tok < V)))
    n_sent = int(np.count_nonzero(tok == S))
    report["tokens"] = n_words_tokens
    log(f"tokens: {n_words_tokens} words, {n_sent} sentence starts")

    # ---- Frequency unigram (context-free scores): AOSP f calibrated against a corpus's word counts, as in v1 ---------
    if args.unigram_corpus:
        uni = np.zeros(V, np.int64)
        n_excl = 0
        for text in read_leipzig(args.unigram_corpus):
            if excluder.overlaps(text):
                n_excl += 1
                continue
            for tk in TOKEN_RE.findall(text):
                wid = key_to_id.get(tk.lower()) if tk[0].isalpha() else None
                if wid is not None:
                    uni[wid] += 1
        name = "unigram-calibration:" + os.path.basename(args.unigram_corpus).split(".")[0]
        report["sources"][name] = {"lines_excluded_eval_overlap": n_excl}
        log(f"unigram counts from {args.unigram_corpus} ({n_excl} lines dropped for eval overlap)")
    else:
        uni = np.bincount(tok[(tok >= 0) & (tok < V)], minlength=V)
    total = uni.sum()
    xs, ys = [], []
    for i, k in enumerate(keys):
        if uni[i] >= 30 and not info[k]["supp"]:
            xs.append(info[k]["f"])
            ys.append(math.log(uni[i] / total))
    xs, ys = np.array(xs, float), np.array(ys, float)
    slope = ((xs - xs.mean()) * (ys - ys.mean())).sum() / ((xs - xs.mean()) ** 2).sum()
    icpt = ys.mean() - slope * xs.mean()
    log(f"unigram calibration: lnP = {icpt:.3f} + {slope:.4f} * f  (n={len(xs)})")
    lnp_uni = []
    for i, k in enumerate(keys):
        a = icpt + slope * info[k]["f"]
        if uni[i] >= 30 and not info[k]["supp"]:
            a = 0.75 * a + 0.25 * math.log(uni[i] / total)
        lnp_uni.append(a)
    z = math.log(sum(math.exp(v) for v in lnp_uni))
    unigram_q = bytes(quantise(v - z) for v in lnp_uni)

    # ---- N-gram counts ----------------------------------------------------------------------------------------------
    raw = {}
    for n in range(2, ORDER + 1):
        raw[n] = count_windows(tok, n, V)
        log(f"order {n}: {len(raw[n][0])} distinct (incl. break-initial)")
    del tok

    # Stored candidates per order: first token is a word or <s> (never U). Adjusted counts: raw for the top order and
    # for <s>-initial n-grams, else the number of distinct left extensions (continuation count).
    grams = {}
    for n in range(2, ORDER + 1):
        k, c = raw[n]
        keep = first_token(k, n) != U
        grams[n] = {"keys": k[keep], "raw": c[keep]}
    for n in range(2, ORDER + 1):
        g = grams[n]
        if n == ORDER:
            g["a"] = g["raw"].copy()
        else:
            hk = raw[n + 1][0]
            sk, sc = np.unique(suffix(hk, n + 1), return_counts=True)
            pos, found = lookup(sk, g["keys"])
            cont = np.where(found, sc[pos], g["raw"])
            g["a"] = np.where(first_token(g["keys"], n) == S, g["raw"], cont).astype(np.int64)
    # Unigram continuation counts: distinct bigram types ending in each word.
    a1 = np.bincount((raw[2][0] & MASK16).astype(np.int64), minlength=V)[:V].astype(np.int64)
    del raw

    # ---- Interpolated modified KN probabilities ---------------------------------------------------------------------
    def disc_of(a, D):
        return np.where(a >= 3, D[3], np.where(a == 2, D[2], np.where(a == 1, D[1], 0.0)))

    D1, nn = discounts(a1[a1 > 0])
    denom = a1.sum()
    gamma0 = (D1[1] * nn[0] + D1[2] * nn[1] + D1[3] * np.count_nonzero(a1 >= 3)) / denom
    p1 = np.maximum(a1 - disc_of(a1, D1), 0) / denom + gamma0 / V
    log(f"order 1: D={['%.3f' % d for d in D1[1:]]}, sum p={p1.sum():.6f}")
    probs = {1: p1}
    bows_full = {}
    for n in range(2, ORDER + 1):
        g = grams[n]
        D, _ = discounts(g["a"])
        ctx, uctx, inv = group(g["keys"])
        a = g["a"].astype(float)
        den = np.bincount(inv, weights=a)
        N1 = np.bincount(inv, weights=(g["a"] == 1))
        N2 = np.bincount(inv, weights=(g["a"] == 2))
        N3 = np.bincount(inv, weights=(g["a"] >= 3))
        gam = (D[1] * N1 + D[2] * N2 + D[3] * N3) / den
        sfx = suffix(g["keys"], n)
        if n == 2:
            plow = p1[sfx.astype(np.int64)]
        else:
            pos, found = lookup(grams[n - 1]["keys"], sfx)
            assert found.all(), f"order {n}: missing lower-order suffixes"
            plow = probs[n - 1][pos]
        p = (a - disc_of(g["a"], D)) / den[inv] + gam[inv] * plow
        probs[n] = p
        g["ctx_keys"], g["inv"], g["plow"] = uctx, inv, plow
        bows_full[n] = gam
        log(f"order {n}: {len(p)} n-grams, {len(uctx)} contexts, D={['%.3f' % d for d in D[1:]]}")

    # ---- Entropy pruning (Stolcke): relative-entropy cost of dropping each n-gram, against the full model ------------
    p_start = n_sent / max(1, n_words_tokens + n_sent)
    marg = {}  # marginal P of each stored n-gram of order n (for the contexts of order n + 1)
    m1 = np.append(p1, p_start)  # index V = <s>
    marg[1] = m1
    for n in range(2, ORDER):
        pref = grams[n]["keys"] >> np.uint64(16)
        if n == 2:
            pm = m1[pref.astype(np.int64)]
        else:
            pos, found = lookup(grams[n - 1]["keys"], pref)
            pm = marg[n - 1][pos]
        marg[n] = pm * probs[n]
    cost = {}
    for n in range(2, ORDER + 1):
        g = grams[n]
        p, plow, inv = probs[n], g["plow"], g["inv"]
        if n == 2:
            ph = m1[g["ctx_keys"].astype(np.int64)]
        else:
            pos, found = lookup(grams[n - 1]["keys"], g["ctx_keys"])
            assert found.all()
            ph = marg[n - 1][pos]
        num = np.maximum(1 - np.bincount(inv, weights=p), 1e-12)
        den = np.maximum(1 - np.bincount(inv, weights=plow), 1e-12)
        bow = num / den
        numr, denr = num[inv] + p, den[inv] + plow
        bowr = numr / denr
        d = -ph[inv] * (p * (np.log(plow) + np.log(bowr) - np.log(p)) + num[inv] * (np.log(bowr) - np.log(bow[inv])))
        cost[n] = d
        log(f"order {n}: entropy cost quantiles {np.quantile(d, [0.5, 0.9, 0.99])}")

    fixed_bytes = 48 + 8 * SECTION_COUNT + 4 * (V + 1) + sum(len(k) for k in keys) + 3 * V + 2 * V + 4 * (V + 2) * 2 \
        + (V + 1) + 1_250_000 + 200_000 + 8 * SECTION_COUNT + TOP_NEXT * 2 * (V + 1)

    def select(theta):
        keep = {n: cost[n] >= theta for n in range(2, ORDER + 1)}
        for n in range(ORDER, 2, -1):
            # A kept n-gram's context must stay as an (n-1)-gram.
            kept_ctx = grams[n]["ctx_keys"][np.unique(grams[n]["inv"][keep[n]])]
            pos, found = lookup(grams[n - 1]["keys"], kept_ctx)
            keep[n - 1][pos[found]] = True
        size = fixed_bytes
        for n in range(2, ORDER + 1):
            cnt = int(keep[n].sum())
            size += 3 * cnt
            if n >= 3:
                size += 9 * len(np.unique(grams[n]["inv"][keep[n]]))
        return keep, size

    lo, hi = -30.0, 0.0  # log10 theta
    for _ in range(28):
        mid = (lo + hi) / 2
        _, size = select(10 ** mid)
        if size > args.target_bytes:
            lo = mid
        else:
            hi = mid
    theta = 10 ** hi
    keep, est = select(theta)
    log(f"pruning threshold {theta:.3e}: kept " + ", ".join(f"{n}-grams {int(keep[n].sum())}" for n in range(2, ORDER + 1))
        + f"; estimated {est} bytes")
    report["prune_threshold"] = theta

    # ---- Pruned, quantised backoff model; backoff weights recomputed bottom-up --------------------------------------
    q1 = np.clip(np.round(-np.log(p1) * LOG_SCALE), 0, 255).astype(np.uint8)
    pq1 = np.exp(-q1.astype(float) / LOG_SCALE)
    model = {}
    for n in range(2, ORDER + 1):
        k = grams[n]["keys"][keep[n]]
        q = np.clip(np.round(-np.log(probs[n][keep[n]]) * LOG_SCALE), 0, 255).astype(np.uint8)
        model[n] = {"keys": k, "q": q, "pq": np.exp(-q.astype(float) / LOG_SCALE)}
    del grams, probs, cost

    def bow_lookup(n, ctx_keys):
        """ln bow for order-n contexts ((n-1)-grams), 0 where the context has no stored extensions."""
        m = model[n]
        if n == 2:
            return m["lnbow"][ctx_keys.astype(np.int64)]
        pos, found = lookup(m["ctx"], ctx_keys) if len(m["ctx"]) else (np.zeros(len(ctx_keys), int), np.zeros(len(ctx_keys), bool))
        return np.where(found, m["lnbow"][np.minimum(pos, max(0, len(m["lnbow"]) - 1))], 0.0)

    def ln_prob(n, keys_n):
        """Backoff ln P for order-n keys (context of n-1 tokens + word), using the pruned quantised model."""
        w = (keys_n & MASK16).astype(np.int64)
        if n == 1:
            return np.log(pq1[w])
        m = model[n]
        pos, found = lookup(m["keys"], keys_n)
        out = np.empty(len(keys_n))
        out[found] = np.log(m["pq"][pos[found]])
        miss = ~found
        if miss.any():
            km = keys_n[miss]
            out[miss] = bow_lookup(n, km >> np.uint64(16)) + ln_prob(n - 1, suffix(km, n))
        return out

    bscale = BOW_SCALE
    for n in range(2, ORDER + 1):
        m = model[n]
        ctx = m["keys"] >> np.uint64(16)
        uctx, inv = np.unique(ctx, return_inverse=True)
        lower = np.exp(ln_prob(n - 1, suffix(m["keys"], n)))
        num = np.maximum(1 - np.bincount(inv, weights=m["pq"]), 1e-6)
        den = np.maximum(1 - np.bincount(inv, weights=lower), 1e-6)
        lnbow = np.log(num / den)
        b = np.clip(np.round(lnbow * bscale), -127, 127).astype(np.int8)
        lnb = b.astype(float) / bscale
        if n == 2:
            dense_b = np.zeros(V + 1, np.int8)
            dense_b[uctx.astype(np.int64)] = b
            m["b"] = dense_b
            m["lnbow"] = dense_b.astype(float) / bscale
        else:
            m["ctx"], m["b"], m["lnbow"] = uctx, b, lnb
        log(f"order {n}: bows ln range [{lnb.min():.2f}, {lnb.max():.2f}], clipped {int(np.count_nonzero(np.abs(np.round(lnbow * bscale)) > 127))}")

    # ---- Normalisation and dev perplexity checks ---------------------------------------------------------------------
    allw = np.arange(V, dtype=np.uint64)

    def ln_prob_hist(hist, words=allw):
        n = len(hist) + 1
        base = np.uint64(0)
        for h in hist:
            base = (base << np.uint64(16)) | np.uint64(h)
        return ln_prob(n, (base << np.uint64(16)) | words) if n > 1 else np.log(pq1[words.astype(np.int64)])

    rng = np.random.default_rng(7)
    sums = []
    for n in range(2, ORDER + 1):
        ks = model[n]["keys"][rng.integers(0, len(model[n]["keys"]), 6)]
        for k in ks:
            hist = [int((k >> np.uint64(16 * j)) & MASK16) for j in range(n - 1, 0, -1)]
            sums.append(float(np.exp(ln_prob_hist(hist)).sum()))
    log(f"normalisation check, sum_w P(w|h) over {len(sums)} random contexts: min {min(sums):.3f} max {max(sums):.3f}")
    report["normalisation_sum_range"] = [min(sums), max(sums)]
    for dev_path in args.dev:
        dev = sorted(eval_sentences([dev_path]))
        if dev_path.endswith(".swift"):
            # TypingReplayCorpus: the first 60 literals in file order are the dev split.
            with open(dev_path, encoding="utf-8") as fh:
                lits = re.findall(r'"((?:[^"\\\n]|\\.)*)"', fh.read())
            dev = [tuple(WORD_RE.findall(x)) for x in lits if len(WORD_RE.findall(x)) >= 3][:60]
        tot, cnt, oov = 0.0, 0, 0
        for words in dev:
            hist = [S]
            for w in words:
                wid = key_to_id.get(w)
                if wid is None:
                    oov += 1
                    hist = []
                    continue
                h = hist[-(ORDER - 1):]
                tot += float(ln_prob_hist(h, np.array([wid], np.uint64))[0]) if h else float(np.log(pq1[wid]))
                cnt += 1
                hist.append(wid)
        ppl = math.exp(-tot / max(1, cnt))
        log(f"dev perplexity {ppl:.1f} over {cnt} words ({oov} OOV): {os.path.basename(dev_path)}")
        report.setdefault("dev_perplexity", ppl)  # the first --dev file
        report.setdefault("dev_perplexities", {})[os.path.basename(dev_path)] = ppl

    # ---- Top next words per one-word context (full backoff distribution) ---------------------------------------------
    m2 = model[2]
    rows2 = (m2["keys"] >> np.uint64(16)).astype(np.int64)
    ids2 = (m2["keys"] & MASK16).astype(np.int64)
    lnp2 = np.log(m2["pq"])
    order_uni = [w for w in np.argsort(-pq1) if not offensive[w]][:64]
    row_start = np.searchsorted(rows2, np.arange(V + 2))
    top_offsets = array.array("I", [0])
    top_ids = array.array("H")
    for r in range(V + 1):
        a, b = row_start[r], row_start[r + 1]
        cand = {}
        if b > a:
            sel = np.argsort(-lnp2[a:b], kind="stable")[: TOP_NEXT * 3]
            for j in sel:
                w = int(ids2[a + j])
                if not offensive[w]:
                    cand[w] = float(lnp2[a + j])
        stored = set(ids2[a:b].tolist()) if b > a else set()
        lb = float(m2["lnbow"][r])
        for w in order_uni[: TOP_NEXT * 2]:
            if w not in stored:
                cand.setdefault(int(w), lb + math.log(pq1[w]))
        best = sorted(cand.items(), key=lambda kv: (-kv[1], kv[0]))[:TOP_NEXT]
        top_ids.extend(w for w, _ in best)
        top_offsets.append(len(top_ids))

    # ---- Emit tables ----------------------------------------------------------------------------------------------
    bigram_offsets = array.array("I", row_start[: V + 2].astype(np.uint32).tolist())
    bigram_ids = ids2.astype(np.uint16)
    bigram_q = m2["q"]

    def context_tables(n):
        """Context index (global entry index in the order n-1 table), row offsets, ids, q, bows for order n."""
        m = model[n]
        lower_keys = model[n - 1]["keys"]
        pos, found = lookup(lower_keys, m["ctx"])
        assert found.all(), f"order {n}: a context is not a stored {n - 1}-gram"
        ctx_ids = pos.astype(np.uint32)
        assert np.all(np.diff(ctx_ids.astype(np.int64)) > 0)
        ctx_of_entry = np.searchsorted(m["ctx"], m["keys"] >> np.uint64(16))
        offs = np.searchsorted(ctx_of_entry, np.arange(len(m["ctx"]) + 1)).astype(np.uint32)
        return ctx_ids, offs, (m["keys"] & MASK16).astype(np.uint16), m["q"], m["b"]

    c3, o3, i3, q3, b3 = context_tables(3)
    c4, o4, i4, q4, b4 = context_tables(4)
    log(f"stored: bigrams {len(bigram_ids)}, trigrams {len(i3)} in {len(c3)} contexts, 4-grams {len(i4)} in {len(c4)} contexts")

    key_offsets = array.array("I", [0])
    key_blob = bytearray()
    for k in keys:
        key_blob += k.encode("ascii")
        key_offsets.append(len(key_blob))
    disp_ids = array.array("H")
    disp_offsets = array.array("I", [0])
    disp_blob = bytearray()
    for i, k in enumerate(keys):
        d = info[k]["display"]
        if d != k:
            disp_ids.append(i)
            disp_blob += d.encode("utf-8")
            disp_offsets.append(len(disp_blob))
    flags = bytearray(V)
    for i, k in enumerate(keys):
        f = 0
        if offensive[i]:
            f |= 1
        if info[k]["display"] != k:
            f |= 2
        if info[k]["supp"]:
            f |= 4
        if "'" in k:
            f |= 8
        flags[i] = f

    trie = {"children": {}, "word": None}
    for i, k in enumerate(keys):
        node = trie
        for ch in k.encode("ascii"):
            node = node["children"].setdefault(ch, {"children": {}, "word": None})
        node["word"] = i

    def best_q(node):
        best = 255
        if node["word"] is not None and not offensive[node["word"]]:
            best = unigram_q[node["word"]]
        for child in node["children"].values():
            best = min(best, best_q(child))
        node["best"] = best
        return best

    sys.setrecursionlimit(10000)
    best_q(trie)
    nodes = [(0, trie)]
    queue = collections.deque([trie])
    first_child = {}
    while queue:
        node = queue.popleft()
        kids = sorted(node["children"].items())
        first_child[id(node)] = len(nodes) if kids else 0
        for ch, kid in kids:
            nodes.append((ch, kid))
            queue.append(kid)
    trie_blob = bytearray()
    for ch, node in nodes:
        kids = len(node["children"])
        fc = first_child[id(node)]
        assert fc < (1 << 24) and kids < 256
        wid = node["word"] if node["word"] is not None else 0xFFFF
        trie_blob += struct.pack("<II", fc | (kids << 24), ch | (node["best"] << 8) | (wid << 16))

    buckets = [[] for _ in range(26 * 26)]
    for i, k in enumerate(keys):
        if offensive[i]:
            continue
        letters = k.replace("'", "")
        if not letters:
            continue
        b = (ord(letters[0]) - 97) * 26 + (ord(letters[-1]) - 97)
        buckets[b].append((len(letters), unigram_q[i], i))
    swipe_offsets = array.array("I", [0])
    swipe_ids = array.array("H")
    swipe_lens = bytearray()
    for b in buckets:
        b.sort()
        for ln, _, i in b:
            swipe_ids.append(i)
            swipe_lens.append(min(ln, 255))
        swipe_offsets.append(len(swipe_ids))

    sections = [
        key_offsets.tobytes(), bytes(key_blob), unigram_q, bytes(flags),
        disp_ids.tobytes(), disp_offsets.tobytes(), bytes(disp_blob),
        bytes(trie_blob),
        bigram_offsets.tobytes(), bigram_ids.tobytes(), bigram_q.tobytes(),
        top_offsets.tobytes(), top_ids.tobytes(),
        c3.tobytes(), o3.tobytes(), i3.tobytes(), q3.tobytes(),
        swipe_offsets.tobytes(), swipe_ids.tobytes(), bytes(swipe_lens),
        q1.tobytes(), m2["b"].tobytes(), b3.tobytes(),
        c4.tobytes(), o4.tobytes(), i4.tobytes(), q4.tobytes(), b4.tobytes(),
    ]
    names = ["keyOffsets", "keyBlob", "unigramQ", "flags", "displayIds", "displayOffsets", "displayBlob", "trie",
             "bigramOffsets", "bigramIds", "bigramQ", "topNextOffsets", "topNextIds", "triCtx", "triOffsets",
             "triIds", "triQ", "swipeOffsets", "swipeIds", "swipeLens", "backoffUnigramQ", "bigramCtxBow",
             "triCtxBow", "fourCtx", "fourOffsets", "fourIds", "fourQ", "fourCtxBow"]
    assert len(sections) == SECTION_COUNT == len(names)
    assert sys.byteorder == "little"
    header_size = 48
    offset = (header_size + 8 * SECTION_COUNT + 7) & ~7
    table, body = [], bytearray()
    for s in sections:
        pad = ((offset + 7) & ~7) - offset
        body += b"\0" * pad
        offset += pad
        table.append((offset, len(s)))
        body += s
        offset += len(s)
    header = MAGIC + struct.pack("<IIIffIIIIfI", VERSION, V, SECTION_COUNT, LOG_SCALE, LEGACY_BACKOFF, S, len(nodes),
                                 len(c3), len(c4), BOW_SCALE, 0)
    assert len(header) == header_size
    out = bytearray(header)
    for off, ln in table:
        out += struct.pack("<II", off, ln)
    out += b"\0" * (((header_size + 8 * SECTION_COUNT + 7) & ~7) - len(out))
    out += body
    with open(args.out, "wb") as fh:
        fh.write(out)
    log(f"wrote {args.out}: {len(out)} bytes")
    report["bytes"] = len(out)
    report["sections"] = {nm: len(s) for nm, s in zip(names, sections)}
    report["ngrams"] = {"bigrams": len(bigram_ids), "trigrams": len(i3), "trigram_contexts": len(c3),
                        "fourgrams": len(i4), "fourgram_contexts": len(c4)}
    for nm, s in zip(names, sections):
        log(f"  {nm:16s} {len(s):>10d}")
    if args.report:
        with open(args.report, "w") as fh:
            json.dump(report, fh, indent=2, sort_keys=True)


if __name__ == "__main__":
    main()
