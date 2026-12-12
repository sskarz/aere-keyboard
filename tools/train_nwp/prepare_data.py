#!/usr/bin/env python3
"""Builds the training set for the neural next-word model (see DATA_SOURCES.md for sources and licences).

Inputs are untrusted data: they are only parsed (parquet / CSV readers), nothing is executed.

  python -I tools/train_nwp/prepare_data.py --data <download dir> --kbdict AereKeyboard/Resources/en_US.kbdict \
      --exclude-swift AereKeyboardTests --exclude-json <benchmarks/corpus/typing/sentences.json> \
      --exclude-json <benchmarks/corpus/dictation/scripts.json> --out <cache dir>

Steps:
1. Sentences from each source, lower-cased and tokenised into kbdict keys ([a-z'], ’ folded to ') and commas.
2. Every sentence in the evaluation corpora (all string literals of 3+ words in AereKeyboardTests/*.swift, which
   includes TypingReplayCorpus, and every string in the benchmark JSON files) is removed from training: exact match,
   or any shared word 5-gram. The script asserts zero overlap after filtering.
3. Vocabulary: the 16,380 most frequent training words that are kbdict words, ordered by kbdict id (so a typed
   prefix is one contiguous range of model ids), after 4 specials: <unk> <s> </s> ",".
4. Writes tokens.u16 (flat, one sentence after another), offsets.u32 (sentence starts), vocab_kbdict_ids.u16,
   vocab.txt, and stats.json.
"""

import argparse
import collections
import csv
import json
import os
import re
import struct
import sys

SPECIALS = ["<unk>", "<s>", "</s>", ","]
UNK, BOS, EOS, COMMA = 0, 1, 2, 3
VOCAB_SIZE = 16384

WORD_RE = re.compile(r"[a-z]+(?:'[a-z]+)*|,|[0-9]+")
SENT_SPLIT = re.compile(r"(?<=[.!?])[\"')\]]*\s+|\n+")
BAD_CHARS = re.compile(r"[@#/\\<>{}\[\]|_=+*^~`$%&]|https?:|www\.")
CONVERSATIONAL = {"i", "you", "we", "my", "your", "me", "us", "our", "i'm", "you're", "we're", "let's", "i'll",
                  "i've", "don't", "can't", "thanks", "please", "hey", "hi", "yeah", "ok", "okay", "lol"}


def log(*a):
    print(*a, file=sys.stderr, flush=True)


def read_kbdict_keys(path):
    data = open(path, "rb").read()
    assert data[:4] == b"KBLM"
    v = struct.unpack_from("<I", data, 8)[0]
    def section(i):
        return struct.unpack_from("<II", data, 48 + 8 * i)
    off0, len0 = section(0)
    off1, len1 = section(1)
    off3, len3 = section(3)
    offsets = struct.unpack_from(f"<{v + 1}I", data, off0)
    blob = data[off1:off1 + len1]
    keys = [blob[offsets[i]:offsets[i + 1]].decode("ascii") for i in range(v)]
    flags = data[off3:off3 + len3]
    return keys, flags


def normalise(text):
    text = text.replace("’", "'").replace("‘", "'").replace("“", '"').replace("”", '"')
    return text


def tokens_of(sentence):
    """Lower-case word tokens and commas, or None for a sentence that isn't plain prose."""
    s = sentence.strip()
    if not s or BAD_CHARS.search(s):
        return None
    toks = WORD_RE.findall(s.lower())
    # Drop trailing / leading commas, collapse repeats.
    out = []
    for t in toks:
        if t == "," and (not out or out[-1] == ","):
            continue
        out.append(t)
    while out and out[-1] == ",":
        out.pop()
    return out or None


def split_sentences(text):
    for part in SENT_SPLIT.split(normalise(text)):
        part = part.strip()
        if part:
            yield part


def words_only(toks):
    return tuple(t for t in toks if t != ",")


# ---------------------------------------------------------------------------------------------- sources


def soda_sentences(path, limit_dialogues, skip=0):
    import pyarrow.parquet as pq
    pf = pq.ParquetFile(path)
    n = 0
    for batch in pf.iter_batches(batch_size=4096, columns=["dialogue"]):
        for dialogue in batch.column(0).to_pylist():
            n += 1
            if n > limit_dialogues:
                return
            if n <= skip:
                continue
            for utt in dialogue or []:
                yield from split_sentences(utt)


def spc_sentences(paths):
    csv.field_size_limit(10 ** 8)
    for p in paths:
        with open(p, newline="", encoding="utf-8") as fh:
            for row in csv.DictReader(fh):
                conv = row.get("Best Generated Conversation") or ""
                for line in conv.split("\n"):
                    line = re.sub(r"^\s*User\s*\d\s*:\s*", "", line)
                    if "[" in line:  # "[user 1's name]" placeholders
                        line = re.sub(r"\[[^\]]*\]", "", line)
                    yield from split_sentences(line)


def fineweb_sentences(path, limit_docs, skip=0):
    import pyarrow.parquet as pq
    if limit_docs <= 0:
        return
    n = 0
    for batch in pq.ParquetFile(path).iter_batches(batch_size=2048, columns=["text"]):
        for text in batch.column(0).to_pylist():
            n += 1
            if n > limit_docs:
                return
            if n <= skip:
                continue
            yield from split_sentences(text or "")


def lm_corpus_sources(args):
    """The n-gram language model's everyday corpora (tools/LANGUAGE_DATA_SOURCES.md, already in the app's notices):
    Tatoeba, Taskmaster-1/2 and the Leipzig 2018 web corpus (conversational filter), read with
    tools/build_language_model.py's own readers. Yields (name, generator factory, is_web, breaks)."""
    tools = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    if tools not in sys.path:
        sys.path.insert(0, tools)
    import build_language_model as blm
    out = []
    if args.tatoeba:
        out.append(("tatoeba", lambda: blm.read_tatoeba(args.tatoeba), False, blm.TATOEBA_BREAK))
    if args.taskmaster:
        out.append(("taskmaster", lambda: blm.read_taskmaster(args.taskmaster), False, blm.TASKMASTER_BREAK))
    if args.leipzig:
        def leipzig():
            for path in args.leipzig:
                for line in blm.read_leipzig(path):
                    if blm.conversational(line):
                        yield line
        out.append(("leipzig-web", leipzig, False, None))
    return out


# ---------------------------------------------------------------------------------------------- exclusions


STRING_LITERAL = re.compile(r'"((?:[^"\\\n]|\\.)*)"')


def exclusion_sentences(swift_dirs, json_files):
    out = set()
    for d in swift_dirs:
        for name in sorted(os.listdir(d)):
            if not name.endswith(".swift"):
                continue
            src = open(os.path.join(d, name), encoding="utf-8").read()
            for m in STRING_LITERAL.finditer(src):
                lit = m.group(1).replace("\\n", "\n").replace("\\'", "'")
                for sent in split_sentences(lit):
                    toks = tokens_of(sent.replace("\\", " "))
                    if toks and len(words_only(toks)) >= 3:
                        out.add(words_only(toks))
    def walk(x):
        if isinstance(x, str):
            for sent in split_sentences(x):
                toks = tokens_of(sent)
                if toks and len(words_only(toks)) >= 2:
                    out.add(words_only(toks))
        elif isinstance(x, list):
            for y in x:
                walk(y)
        elif isinstance(x, dict):
            for y in x.values():
                walk(y)
    for f in json_files:
        walk(json.load(open(f, encoding="utf-8")))
    return out


def run_dedupe(tool, lines, workdir):
    """The set of `lines` that the project's dedupe tool drops (it reads the eval sets from the Swift sources)."""
    import subprocess
    src = os.path.join(workdir, "dedupe_in.txt")
    kept = os.path.join(workdir, "dedupe_kept.txt")
    dropped = os.path.join(workdir, "dedupe_dropped.txt")
    with open(src, "w", encoding="utf-8") as fh:
        for line in lines:
            fh.write(line + "\n")
    subprocess.run([sys.executable, "-I", tool, src, "-o", kept, "--dropped", dropped], check=True,
                   stderr=subprocess.DEVNULL)
    out = set(l.rstrip("\n") for l in open(dropped, encoding="utf-8"))
    for p in (src, kept, dropped):
        os.remove(p)
    return out


def five_grams(words):
    return {words[i:i + 5] for i in range(len(words) - 4)}


def overlaps(words, excl_sents, excl_5):
    if words in excl_sents:
        return True
    for i in range(len(words) - 4):
        if words[i:i + 5] in excl_5:
            return True
    return False


# ---------------------------------------------------------------------------------------------- main


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True)
    ap.add_argument("--kbdict", required=True)
    ap.add_argument("--exclude-swift", action="append", default=[])
    ap.add_argument("--exclude-json", action="append", default=[])
    ap.add_argument("--out", required=True)
    ap.add_argument("--soda-dialogues", type=int, default=1_200_000)
    ap.add_argument("--fineweb-docs", type=int, default=400_000)
    ap.add_argument("--soda-skip", type=int, default=0, help="skip the first N dialogues (an extra-data set)")
    ap.add_argument("--fineweb-skip", type=int, default=0, help="skip the first N documents")
    ap.add_argument("--no-spc", action="store_true", help="leave Synthetic-Persona-Chat out")
    ap.add_argument("--no-soda", action="store_true")
    ap.add_argument("--no-fineweb", action="store_true")
    ap.add_argument("--tatoeba", default="", help="eng_sentences.tsv.bz2 (the n-gram LM's corpus)")
    ap.add_argument("--taskmaster", nargs="*", default=[], help="Taskmaster-1/2 JSON files")
    ap.add_argument("--leipzig", nargs="*", default=[], help="Leipzig web corpus tarball(s), conversational filter")
    ap.add_argument("--vocab-from", default="", help="a previous output dir: reuse its vocabulary (same model ids)")
    ap.add_argument("--max-repeat", type=int, default=30, help="cap on copies of one exact sentence")
    ap.add_argument("--dedupe-tool", default="", help="tools/dedupe_against_eval.py: drop (and re-check) with it too")
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)

    keys, flags = read_kbdict_keys(args.kbdict)
    key_id = {k: i for i, k in enumerate(keys)}
    log(f"kbdict: {len(keys)} words")

    excl_sents = exclusion_sentences(args.exclude_swift, args.exclude_json)
    excl_5 = set()
    for s in excl_sents:
        excl_5 |= five_grams(s)
    log(f"exclusions: {len(excl_sents)} sentences, {len(excl_5)} 5-grams")

    sources = [
        ("soda", lambda: iter(()) if args.no_soda else soda_sentences(os.path.join(args.data, "soda/train.parquet"),
                                                                      args.soda_dialogues, args.soda_skip), False, None),
        ("synthetic-persona-chat", lambda: spc_sentences([] if args.no_spc else [
            os.path.join(args.data, "spc/train.csv"), os.path.join(args.data, "spc/new.csv")]), False, None),
        ("fineweb", lambda: iter(()) if args.no_fineweb else fineweb_sentences(
            os.path.join(args.data, "fineweb/000_00000.parquet"), args.fineweb_docs, args.fineweb_skip), True, None),
    ] + lm_corpus_sources(args)

    kept = []  # token lists, space-joined (one string per sentence keeps memory low)
    raw = []   # the same sentences as text (for the project's dedupe tool)
    stats = {}
    repeat = collections.Counter()
    for name, gen, is_web, breaks in sources:
        st = collections.Counter()
        for sent in gen():
            st["seen"] += 1
            toks = tokens_of(sent)
            if not toks:
                st["not_prose"] += 1
                continue
            if breaks:
                # Stock names ("Tom", "Mary") and "assistant" become <unk>, as they are context breaks in the n-gram.
                toks = ["<brk>" if t in breaks else t for t in toks]
            words = words_only(toks)
            n = len(words)
            if is_web:
                # Short, conversational web sentences only.
                if not (3 <= n <= 16) or not (CONVERSATIONAL & set(words)) and not sent.rstrip().endswith("?"):
                    st["web_filtered"] += 1
                    continue
            elif not (1 <= n <= 30):
                st["length"] += 1
                continue
            oov = sum(1 for w in words if w not in key_id and w != "<brk>")
            if oov > (0 if is_web else max(1, n // 6)):
                st["oov"] += 1
                continue
            if overlaps(words, excl_sents, excl_5):
                st["eval_overlap_removed"] += 1
                continue
            key = " ".join(toks)
            repeat[key] += 1
            if repeat[key] > args.max_repeat:
                st["repeat_cap"] += 1
                continue
            kept.append(key)
            raw.append(" ".join(sent.split()))
            st["kept"] += 1
            st["words"] += n
        stats[name] = dict(st)
        log(name, dict(st))

    # The project's own filter (docs/benchmarks/eval-protocol.md, rule 6), on the raw sentences: it also covers the
    # locked set. Its decisions are only used to drop lines; nothing it drops is printed or kept.
    official = {}
    if args.dedupe_tool:
        dropped = run_dedupe(args.dedupe_tool, raw, args.out)
        before = len(kept)
        keep_idx = [i for i, line in enumerate(raw) if line not in dropped]
        kept = [kept[i] for i in keep_idx]
        raw = [raw[i] for i in keep_idx]
        official = {"tool": os.path.basename(args.dedupe_tool), "dropped": before - len(kept)}
        log(f"dedupe tool dropped {before - len(kept)} sentences")

    # Assert zero overlap with every evaluation sentence (exact or shared 5-gram).
    bad = sum(1 for toks in kept if overlaps(words_only(toks.split(" ")), excl_sents, excl_5))
    assert bad == 0, f"{bad} training sentences overlap the evaluation corpora"
    if args.dedupe_tool:
        recheck = run_dedupe(args.dedupe_tool, raw, args.out)
        assert not recheck, f"{len(recheck)} training sentences still overlap per {args.dedupe_tool}"
        official["dropped_on_recheck"] = 0
    stats["overlap_check"] = {"eval_sentences": len(excl_sents), "eval_5grams": len(excl_5), "overlapping_after_filter": bad,
                              "official_tool": official}

    counts = collections.Counter(t for toks in kept for t in toks.split(" ") if t != "," and t in key_id)
    if args.vocab_from:
        vocab = open(os.path.join(args.vocab_from, "vocab.txt")).read().split("\n")[:-1]
        assert vocab[:len(SPECIALS)] == SPECIALS
        top = vocab[len(SPECIALS):]
    else:
        top = [w for w, _ in counts.most_common(VOCAB_SIZE - len(SPECIALS))]
        top.sort(key=lambda w: key_id[w])
        vocab = SPECIALS + top
    index = {w: i for i, w in enumerate(vocab)}
    total = sum(counts.values())
    covered = sum(counts.get(w, 0) for w in top)
    stats["vocab"] = {"size": len(vocab), "token_coverage": covered / max(1, total)}
    log(f"vocab {len(vocab)}, coverage {covered / total:.4f}")

    import array
    flat = array.array("H")
    offsets = array.array("I", [0])
    for toks in kept:
        flat.extend(index.get(t, UNK) for t in toks.split(" "))
        offsets.append(len(flat))
    with open(os.path.join(args.out, "tokens.u16"), "wb") as fh:
        flat.tofile(fh)
    with open(os.path.join(args.out, "offsets.u32"), "wb") as fh:
        offsets.tofile(fh)
    with open(os.path.join(args.out, "vocab_kbdict_ids.u16"), "wb") as fh:
        array.array("H", [key_id[w] for w in top]).tofile(fh)
    with open(os.path.join(args.out, "vocab.txt"), "w") as fh:
        fh.write("\n".join(vocab) + "\n")
    stats["sentences"] = len(kept)
    stats["tokens"] = len(flat)
    json.dump(stats, open(os.path.join(args.out, "stats.json"), "w"), indent=1)
    log(f"wrote {len(kept)} sentences, {len(flat)} tokens")


if __name__ == "__main__":
    main()
