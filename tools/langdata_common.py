"""Shared pieces of the non-English language data pipeline (tools/build_language_model_intl.py,
tools/make_language_eval_sets.py, tools/eval_language_model.py, tools/build_language_extras.py).

Build-time only; never ships. Inputs are untrusted data: they are only parsed, nothing is extracted or executed.
Sources, licences and pins: docs/research/language-data.md and tools/LANGUAGE_DATA_SOURCES.md.

Keys. The English model's keys are lowercase ASCII `[a-z']`. These languages need diacritics, so their kbdicts set
bit 0 of the header's `keyFlags` word (byte 44, reserved and 0 in en_US.kbdict) and store keys as UTF-8, NFC,
lowercase (Python `str.lower`, the same mapping as Swift's `lowercased()` for these scripts), with `’` folded to `'`.
A key is one or more Latin letters (a-z plus the Latin-1/Latin Extended-A letters below), joined by single
apostrophes or hyphens.
"""

import bz2
import gzip
import json
import math
import re
import struct
import tarfile
import unicodedata

import numpy as np

# Letters a key may contain beyond a-z (lowercase): Latin-1 Supplement and the few Latin Extended-A ones these
# languages use (œ, and names). ß stays ß (its uppercase form ẞ lowercases to it).
EXTRA_LETTERS = "àáâãäåæçèéêëìíîïñòóôõöøùúûüýÿßœ"
KEY_CHARS = "a-z" + EXTRA_LETTERS
KEY_RE = re.compile(rf"^[{KEY_CHARS}]+(?:['\-][{KEY_CHARS}]+)*'?$")
MAX_KEY_CHARS = 30

# Surface tokenisation: words (any Unicode letters, internal apostrophes and hyphens), sentence ends, other symbols.
_L = r"[^\W\d_]"
TOKEN_RE = re.compile(rf"{_L}+(?:['’]{_L}+)*'?(?:-{_L}+(?:['’]{_L}+)*)*|[.!?…]+|[^\s]")
WORD_RE = re.compile(rf"{_L}+(?:['’]{_L}+)*(?:-{_L}+(?:['’]{_L}+)*)*")

# French elision: the clitic keeps its apostrophe and is its own token ("l'homme" -> "l'" "homme", "qu'est-ce" ->
# "qu'" "est-ce"). Lexicalised words stay whole.
FR_ELISION_RE = re.compile(r"^(l|d|j|m|n|s|t|c|ç|qu|jusqu|lorsqu|puisqu|quoiqu)'(.+)$")
FR_LEXICAL = {"aujourd'hui", "quelqu'un", "quelqu'une", "quelqu'uns", "presqu'île", "presqu'îles", "prud'homme",
              "prud'hommes", "prud'homal", "entr'acte", "entr'actes", "c'est-à-dire", "d'accord", "grand'mère",
              "grand'père", "main-d'œuvre", "hors-d'œuvre", "chef-d'œuvre", "chefs-d'œuvre", "rock'n'roll"}
# d'accord is kept whole: it is one lexical item in chat ("ok d'accord") and the bar should offer it as one word.

# Stock names and contributor topics that dominate Tatoeba translations (as TATOEBA_BREAK in the English build):
# they become context breaks there so the bar doesn't learn them as sentence starts.
TATOEBA_BREAK_COMMON = {"tom", "tom's", "toms", "mary", "mary's", "rima", "layla", "skura", "ziri", "sami", "yanni",
                        "mennad", "baya", "boston", "tatoeba", "taninna", "nuja", "tamazight", "kabyle", "kabyles",
                        "kabylie", "kabylia", "cabilia", "kabylei", "kabylisch", "berber", "berbère", "berbères",
                        "bereber", "bereberes", "berbere", "berberes", "berberisch", "algeria", "argelia", "algérie",
                        "algerien", "argélia", "algerian", "argelino", "algérien", "algerier", "argelina"}

LANGS = {
    "es": {
        # kbdict byte budget: 6 MB for the language minus its accent map and English homograph list.
        "target_bytes": 5_700_000,
        "locale": "es_ES", "aosp": "es", "tatoeba": "spa", "cv": "es", "massive": "es-ES", "oasst": "es",
        "breaks": {"maría", "tomás", "tomasa"},
        "chat": {"jaja": 130, "jajaja": 125, "jajajaja": 105, "jeje": 105, "porfa": 110, "finde": 105, "tqm": 90,
                 "xd": 95, "ok": 160, "okey": 120, "wifi": 115, "app": 135, "email": 130, "whatsapp": 130,
                 "emoji": 105, "online": 125, "selfie": 100, "iphone": 120, "ipad": 105, "youtube": 120,
                 "instagram": 115, "tiktok": 105, "lol": 95, "bss": 85, "xq": 95, "pq": 100, "tb": 95},
    },
    "fr": {
        # kbdict byte budget: 6 MB for the language minus its accent map and English homograph list.
        "target_bytes": 5_520_000,
        "locale": "fr_FR", "aosp": "fr", "tatoeba": "fra", "cv": "fr", "massive": "fr-FR", "oasst": "fr",
        "breaks": {"marie", "manon"},
        "chat": {"mdr": 125, "ptdr": 100, "lol": 115, "stp": 115, "svp": 115, "dsl": 100, "jsp": 95, "slt": 95,
                 "tkt": 100, "bcp": 105, "pk": 95, "ok": 160, "okay": 120, "wifi": 115, "app": 120, "appli": 115,
                 "email": 120, "mail": 135, "whatsapp": 125, "emoji": 105, "selfie": 100, "iphone": 120,
                 "ipad": 105, "youtube": 120, "instagram": 115, "tiktok": 105, "bisous": 120, "coucou": 125,
                 "haha": 115, "ouais": 135, "bah": 115, "ben": 115},
    },
    "de": {
        # kbdict byte budget: 6 MB for the language minus its accent map and English homograph list.
        "target_bytes": 5_500_000,
        # German's cased display forms and long compounds make the vocabulary sections dearer: 45k words leave more
        # room for n-grams (dev: OOV 3.82% vs 3.74%, top-3 24.27% vs 23.64% at 50k).
        "max_vocab": 45_000,
        "locale": "de_DE", "aosp": "de", "tatoeba": "deu", "cv": "de", "massive": "de-DE", "oasst": "de",
        "breaks": {"maria", "marias"},
        "chat": {"lol": 115, "haha": 125, "hahaha": 110, "hdl": 100, "hdgdl": 85, "lg": 105, "vlt": 95, "ok": 165,
                 "okay": 145, "nö": 105, "jo": 110, "gell": 100, "iphone": 120, "ipad": 105, "whatsapp": 130,
                 "app": 135, "apps": 115, "email": 120, "e-mail": 135, "emoji": 105, "selfie": 100,
                 "youtube": 120, "instagram": 115, "tiktok": 105, "wlan": 120, "handy": 135, "sorry": 115,
                 "bzw": 110, "usw": 110},
    },
    "pt": {
        # kbdict byte budget: 6 MB for the language minus its accent map and English homograph list.
        "target_bytes": 5_680_000,
        "locale": "pt_BR", "aosp": "pt_BR", "tatoeba": "por", "cv": "pt", "massive": "pt-PT", "oasst": "pt-BR",
        "breaks": {"maria", "tomás"},
        "chat": {"kkk": 115, "kkkk": 115, "kkkkk": 105, "rs": 105, "rsrs": 105, "vc": 135, "vcs": 110, "tb": 110,
                 "tbm": 115, "pq": 125, "blz": 110, "obg": 110, "vlw": 105, "msg": 105, "td": 100, "bjs": 100,
                 "ok": 160, "haha": 115, "hahaha": 105, "whatsapp": 130, "zap": 110, "iphone": 120, "ipad": 105,
                 "youtube": 120, "instagram": 115, "tiktok": 105, "email": 120, "app": 130, "emoji": 105,
                 "selfie": 100, "wifi": 115, "né": 130, "tá": 140, "tô": 125, "pra": 150, "pro": 135},
    },
    # Telugu typed in English letters (tools/langdata_te.py): no word list and no romanized chat corpus exist under a
    # licence we accept, so its training text is its own mix (`te_lines` in the build).
    "te": {
        "target_bytes": 3_900_000, "max_vocab": 42_000,
        "locale": "te_Latn", "aosp": None, "tatoeba": "tel", "massive": "te-IN",
        "min_count": 3, "breaks": set(), "chat": {},
        "eval": ["AereKeyboardTests/Fixtures/telugu-dev.tsv", "AereKeyboardTests/Fixtures/telugu-test.tsv"],
    },
}

DISPLAY_OVERRIDES = {"iphone": "iPhone", "ipad": "iPad", "youtube": "YouTube", "instagram": "Instagram",
                     "tiktok": "TikTok", "whatsapp": "WhatsApp", "e-mail": "E-Mail", "wlan": "WLAN",
                     "handy": "Handy"}


def clean_text(s):
    s = s.replace("’", "'").replace("‘", "'").replace("“", '"').replace("”", '"').replace("«", '"')
    s = s.replace("»", '"').replace("„", '"').replace(" ", " ").replace(" ", " ")
    return unicodedata.normalize("NFC", s).strip()


def norm_key(word):
    """Lookup key of a surface word (NFC, lowercase, ’ -> '), or None when it isn't a valid key."""
    k = unicodedata.normalize("NFC", word.replace("’", "'")).lower()
    if len(k) > MAX_KEY_CHARS or not KEY_RE.match(k):
        return None
    return k


def fold(s):
    """ASCII folding of a key: diacritics stripped, ß -> ss, œ -> oe, æ -> ae, ø -> o (what a user types without
    accents)."""
    s = s.replace("ß", "ss").replace("œ", "oe").replace("æ", "ae").replace("ø", "o")
    d = unicodedata.normalize("NFD", s)
    return "".join(c for c in d if not unicodedata.combining(c))


def fold_german_digraph(s):
    """German transliteration: ä -> ae, ö -> oe, ü -> ue, ß -> ss (then the plain fold)."""
    return fold(s.replace("ä", "ae").replace("ö", "oe").replace("ü", "ue"))


def swipe_letter(ch):
    """Swipe bucket letter (a-z) of a key character, or None."""
    f = fold(ch)
    return f[0] if f and "a" <= f[0] <= "z" else None


def letter_count(key):
    return sum(1 for c in key if c not in "'-")


def split_surface(lang, tok, vocab=None):
    """Surface pieces (case kept) of one word token: French elisions are split off ("L'homme" -> "L'" "homme"); a
    hyphenated token whose key is not in `vocab` is split at its hyphens (with `vocab` None, only elisions split)."""
    tok = unicodedata.normalize("NFC", tok.replace("’", "'"))
    k = tok.lower()
    if lang == "fr" and k not in FR_LEXICAL:
        m = FR_ELISION_RE.match(k)
        if m:
            cut = len(m.group(1)) + 1
            return [tok[:cut]] + split_surface(lang, tok[cut:], vocab)
    if vocab is None or k in vocab or "-" not in k:
        return [tok]
    out = []
    for part in tok.split("-"):
        if part:
            out.extend(split_surface(lang, part, vocab))
    return out


def split_token(lang, tok, vocab=None):
    """Lowercase keys of one word token (see split_surface)."""
    return [p.lower() for p in split_surface(lang, tok, vocab)]


def tokens(text):
    """Surface tokens of a cleaned line: ('w', word) | ('.', end) | ('x', other)."""
    for t in TOKEN_RE.findall(text):
        c = t[0]
        if c.isalpha():
            yield "w", t
        elif c in ".!?…":
            yield ".", t
        else:
            yield "x", t


def word_keys(lang, text, vocab=None):
    """Lowercase keys of every word of a line (eval-overlap checks, counting)."""
    out = []
    for kind, t in tokens(text):
        if kind == "w":
            out.extend(split_token(lang, t, vocab))
    return out


# ---- Sources ----------------------------------------------------------------------------------------------------

def read_tatoeba(path):
    """(sentence id, text) of a Tatoeba per-language export."""
    with bz2.open(path, "rt", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 3:
                yield parts[0], clean_text(parts[2])


def read_massive(path, locale, partitions):
    """MASSIVE 1.1 utterances of one locale (streamed from the tarball, never extracted)."""
    with tarfile.open(path, mode="r:gz") as tar:
        member = tar.getmember(f"1.1/data/{locale}.jsonl")
        for raw in tar.extractfile(member):
            row = json.loads(raw)
            if row.get("partition") in partitions:
                yield row["id"], clean_text(row["utt"])


def read_cv(path):
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            line = clean_text(line)
            if line:
                yield line


SENT_SPLIT_RE = re.compile(r"(?<=[.!?…])[\"')\]]*\s+(?=[\"'(¿¡]?[A-ZÀ-Ý])")
BAD_TEXT_RE = re.compile(r"https?:|www\.|\.com\b|@|#|\d{4,}|[{}<>|\[\]=_*~^\\/$%&+`]|\.\.\.|--|^\s*[-•]\s")


def read_oasst(path, lang, roles=("prompter", "assistant"), max_words=40):
    """OASST2 messages in `lang` by `roles`, split into lines and sentences of 2..max_words words; markdown, code and
    URLs are dropped."""
    with gzip.open(path, "rt", encoding="utf-8") as fh:
        for line in fh:
            m = json.loads(line)
            if m.get("lang") != lang or m.get("deleted") or m.get("synthetic") or m.get("role") not in roles:
                continue
            text = m.get("text") or ""
            if "```" in text:
                continue
            for para in text.split("\n"):
                para = para.strip()
                if not para or BAD_TEXT_RE.search(para) or para.startswith(("#", "|", ">")):
                    continue
                for s in SENT_SPLIT_RE.split(para):
                    s = clean_text(s)
                    n = len(WORD_RE.findall(s))
                    if 2 <= n <= max_words:
                        yield s


# ---- Eval files -----------------------------------------------------------------------------------------------------

def read_eval(path):
    """Sentences of a tools/langeval/*.tsv file (source<TAB>id<TAB>text)."""
    out = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            if line.startswith("#") or not line.strip():
                continue
            parts = line.rstrip("\n").split("\t")
            out.append(parts[-1])
    return out


# ---- kbdict reader (Python mirror of LanguageModel.swift) --------------------------------------------------------

class KBDict:
    SECTIONS = ["keyOffsets", "keyBlob", "unigramQ", "flags", "displayIds", "displayOffsets", "displayBlob", "trie",
                "bigramOffsets", "bigramIds", "bigramQ", "topNextOffsets", "topNextIds", "triCtx", "triOffsets",
                "triIds", "triQ", "swipeOffsets", "swipeIds", "swipeLens", "backoffUnigramQ", "bigramCtxBow",
                "triCtxBow", "fourCtx", "fourOffsets", "fourIds", "fourQ", "fourCtxBow"]
    DTYPES = {"keyOffsets": "<u4", "keyBlob": "u1", "unigramQ": "u1", "flags": "u1", "displayIds": "<u2",
              "displayOffsets": "<u4", "displayBlob": "u1", "trie": "<u4", "bigramOffsets": "<u4",
              "bigramIds": "<u2", "bigramQ": "u1", "topNextOffsets": "<u4", "topNextIds": "<u2", "triCtx": "<u4",
              "triOffsets": "<u4", "triIds": "<u2", "triQ": "u1", "swipeOffsets": "<u4", "swipeIds": "<u2",
              "swipeLens": "u1", "backoffUnigramQ": "u1", "bigramCtxBow": "i1", "triCtxBow": "i1",
              "fourCtx": "<u4", "fourOffsets": "<u4", "fourIds": "<u2", "fourQ": "u1", "fourCtxBow": "i1"}

    def __init__(self, path):
        data = open(path, "rb").read()
        assert data[:4] == b"KBLM"
        (self.version, self.V, nsec, self.log_scale, _, self.S, _, self.c3, self.c4, self.bow_scale,
         self.key_flags) = struct.unpack_from("<IIIffIIIIfI", data, 4)
        assert self.version == 2 and nsec == 28
        self.size = len(data)
        self.s = {}
        for i, name in enumerate(self.SECTIONS):
            off, ln = struct.unpack_from("<II", data, 48 + 8 * i)
            self.s[name] = np.frombuffer(data, dtype=self.DTYPES[name], count=ln // np.dtype(self.DTYPES[name]).itemsize,
                                         offset=off)
        ko, kb = self.s["keyOffsets"], self.s["keyBlob"].tobytes()
        self.keys = [kb[ko[i]:ko[i + 1]].decode("utf-8") for i in range(self.V)]
        self.key_to_id = {k: i for i, k in enumerate(self.keys)}
        self.display = list(self.keys)
        db, do = self.s["displayBlob"].tobytes(), self.s["displayOffsets"]
        for j, wid in enumerate(self.s["displayIds"]):
            self.display[int(wid)] = db[do[j]:do[j + 1]].decode("utf-8")
        self.offensive = (self.s["flags"] & 1).astype(bool)
        self.lnuni = -self.s["unigramQ"].astype(np.float64) / self.log_scale
        self.lnback = -self.s["backoffUnigramQ"].astype(np.float64) / self.log_scale
        self.bow1 = self.s["bigramCtxBow"].astype(np.float64) / self.bow_scale

    @property
    def unicode_keys(self):
        return bool(self.key_flags & 1)

    def _row(self, offsets, i):
        return int(offsets[i]), int(offsets[i + 1])

    def _find(self, ids, lo, hi, w):
        j = lo + int(np.searchsorted(ids[lo:hi], w))
        return j if j < hi and int(ids[j]) == w else None

    def trigram_row(self, h2, h1):
        lo, hi = self._row(self.s["bigramOffsets"], h2)
        e = self._find(self.s["bigramIds"], lo, hi, h1)
        if e is None:
            return None
        ctx = self.s["triCtx"]
        j = int(np.searchsorted(ctx, e))
        return j if j < len(ctx) and int(ctx[j]) == e else None

    def rows(self, hist):
        """hist: up to 3 ids oldest first (S allowed as the oldest)."""
        h1 = hist[-1]
        r3 = self.trigram_row(hist[-2], h1) if len(hist) >= 2 else None
        r4 = None
        if len(hist) >= 3:
            t = self.trigram_row(hist[-3], hist[-2])
            if t is not None:
                lo, hi = self._row(self.s["triOffsets"], t)
                e = self._find(self.s["triIds"], lo, hi, h1)
                if e is not None:
                    ctx = self.s["fourCtx"]
                    j = int(np.searchsorted(ctx, e))
                    if j < len(ctx) and int(ctx[j]) == e:
                        r4 = j
        return h1, r3, r4

    def distribution(self, hist):
        """ln P(w | hist) for every word id (numpy array), full backoff."""
        if not hist:
            return self.lnuni.copy()
        h1, r3, r4 = self.rows(hist)
        b4 = float(self.s["fourCtxBow"][r4]) / self.bow_scale if r4 is not None else 0.0
        b3 = float(self.s["triCtxBow"][r3]) / self.bow_scale if r3 is not None else 0.0
        lp = self.lnback + self.bow1[h1] + b3 + b4
        lo, hi = self._row(self.s["bigramOffsets"], h1)
        ids = self.s["bigramIds"][lo:hi].astype(np.int64)
        lp[ids] = -self.s["bigramQ"][lo:hi].astype(np.float64) / self.log_scale + b3 + b4
        if r3 is not None:
            lo, hi = self._row(self.s["triOffsets"], r3)
            ids = self.s["triIds"][lo:hi].astype(np.int64)
            lp[ids] = -self.s["triQ"][lo:hi].astype(np.float64) / self.log_scale + b4
        if r4 is not None:
            lo, hi = self._row(self.s["fourOffsets"], r4)
            ids = self.s["fourIds"][lo:hi].astype(np.int64)
            lp[ids] = -self.s["fourQ"][lo:hi].astype(np.float64) / self.log_scale
        return lp

    def logprob(self, hist, w):
        if not hist:
            return float(self.lnuni[w])
        h1, r3, r4 = self.rows(hist)
        bow = 0.0
        if r4 is not None:
            lo, hi = self._row(self.s["fourOffsets"], r4)
            j = self._find(self.s["fourIds"], lo, hi, w)
            if j is not None:
                return -float(self.s["fourQ"][j]) / self.log_scale
            bow += float(self.s["fourCtxBow"][r4]) / self.bow_scale
        if r3 is not None:
            lo, hi = self._row(self.s["triOffsets"], r3)
            j = self._find(self.s["triIds"], lo, hi, w)
            if j is not None:
                return bow - float(self.s["triQ"][j]) / self.log_scale
            bow += float(self.s["triCtxBow"][r3]) / self.bow_scale
        lo, hi = self._row(self.s["bigramOffsets"], h1)
        j = self._find(self.s["bigramIds"], lo, hi, w)
        if j is not None:
            return bow - float(self.s["bigramQ"][j]) / self.log_scale
        return bow + float(self.bow1[h1]) + float(self.lnback[w])


def sentence_ids(lang, text, kb):
    """Word ids of a line for scoring, with None for OOV; '.'-type tokens split sentences. Returns a list of
    sentences (lists of (key, id or None))."""
    sents, cur = [], []
    vocab = kb.key_to_id
    for kind, t in tokens(text):
        if kind == "w":
            for k in split_token(lang, t, vocab):
                cur.append((k, vocab.get(k)))
        elif kind == "." and cur:
            sents.append(cur)
            cur = []
    if cur:
        sents.append(cur)
    return sents


def ln(x):
    return math.log(x)
