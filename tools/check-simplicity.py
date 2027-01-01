#!/usr/bin/env python3
"""Ratchet-gated Swift simplicity & strict-typing checks (zero external deps, ~2-3s).

  tools/check-simplicity.py                  # enforce absolute ceilings in tools/simplicity-budget.json
  tools/check-simplicity.py --update         # lower budgets to current counts (never raises)
  tools/check-simplicity.py --against=<ref>  # fail only on net per-rule increases since merge-base(<ref>, HEAD)
  tools/check-simplicity.py --list [rule]    # print current violations (optionally filtered to one rule)
  tools/check-simplicity.py --self-test      # run built-in unit tests

Note on `--against=<ref>`: compares net per-rule totals against merge-base(<ref>, HEAD), so an
increase in one file can be offset by a decrease in another file on the same branch. The standalone
check (no `--against`) enforces the absolute ceilings recorded in tools/simplicity-budget.json.

Scans non-test Swift sources in: Aere/, AereKeyboard/, Shared/.
Symlinks (including scan roots) and test/build directories (`*Tests*`) are skipped.
Comments, strings (including raw strings), and extended regexes are masked while
preserving line numbers and `\\(...)` interpolation code.

Explicit inline waivers require a non-empty reason in a lexed `//` line comment on the same or
previous line (waivers inside string literals are ignored):
  // simplicity:allow <rule> — <reason>
"""
from __future__ import annotations

import io
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
import unittest
from dataclasses import dataclass

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUDGET_FILE = os.path.join(ROOT, "tools", "simplicity-budget.json")
SCAN_ROOTS = ("Aere", "AereKeyboard", "Shared")
SKIP_DIRS = frozenset({".build", "DerivedData", "Pods", "Tests", "UITests"})
MAX_FILE_LINES = 800
MAX_STORED_BOOLS = 3

RULES: dict[str, str] = {
    "empty_catch": (
        "Don't swallow errors in empty `catch {}` blocks. Log, propagate, or handle the error "
        "explicitly (use a discriminated union `enum` result when failure is a valid state)."
    ),
    "force_op": (
        "Don't use `as!` or `try!` force operations. Use `as?` / `try?` / `do-catch` with typed "
        "`guard let` or model invalid states with a discriminated union `enum`."
    ),
    "optional_bool": (
        "Avoid optional `Bool?` (3-state boolean hack). Replace with a discriminated union `enum` "
        "(e.g. `enum Setting { case unknown, enabled, disabled }`) so every state is explicit."
    ),
    "any_bag": (
        "Avoid untyped `[String: Any]` / `: Any` bags. Use a strict `Codable` struct or "
        "discriminated union `enum`; at real Codable/FFI/ObjC boundaries add "
        "`// simplicity:allow any_bag — <reason>`."
    ),
    "switch_default": (
        "Avoid catch-all `default:` in `switch` statements so new enum cases fail to compile until "
        "handled. Match exhaustively (`@unknown default:` is allowed for non-frozen Apple enums)."
    ),
    "bool_soup": (
        f"Avoid >{MAX_STORED_BOOLS} stored `Bool` properties on a single `struct`/`class`/`actor`. "
        "Combine related or mutually exclusive flags into a discriminated union `enum` "
        "(with associated values) so illegal states are unrepresentable."
    ),
    "oversized_file": (
        f"Avoid creating new Swift files over {MAX_FILE_LINES} lines. Split cohesive types or "
        "features into smaller, focused files instead of growing a monolith."
    ),
}

# Compiled scanners
_RE_CODE_TOK = re.compile(r'//[^\n]*|/\*|(#+)/|(#*)("""|")|[()]')
_RE_NON_NL = re.compile(r"[^\n]")
_RE_EMPTY_CATCH = re.compile(r"\bcatch\b(?!\s*:)[^{};]*\{\s*\}")
_RE_FORCE_OP = re.compile(r"(?<![.\w])(?:as|try)!(?!\s*=)")
_RE_OPTIONAL_BOOL = re.compile(r"(?::|->|[\(\[<,])\s*Bool\?(?![A-Za-z0-9_])")
_RE_ANY_BAG = re.compile(r"\[\s*String\s*:\s*Any\s*\]|:\s*Any\b")
_RE_WAIVER = re.compile(r"//\s*simplicity:allow\s+([a-z_]+)\s*(?:—|–|-|:)\s*(.+)")

_RE_SWITCH_TOK = re.compile(r"[()\[\]{};\n]|@unknown\b|default\s*:|[^\s()\[\]{};]+")
_RE_DEFAULT_TOK = re.compile(r"default\s*:")
_RE_BOOL_SEG = re.compile(r"([{};\n])")
_RE_TYPE_DECL = re.compile(r"\b(struct|class|actor)\s+([A-Za-z_][A-Za-z0-9_]*)\b")
_RE_TYPE_PREFIX = re.compile(
    r"^(?:@[A-Za-z_][A-Za-z0-9_.]*(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|private|internal|fileprivate|open|final|indirect|nonisolated)\s+)*$"
)
_RE_STORED_BOOL = re.compile(
    r"^(?:@[A-Za-z_][A-Za-z0-9_.]*(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|private|internal|fileprivate|open|nonisolated|final|lazy|weak|unowned)"
    r"(?:\(\s*(?:set|unsafe)\s*\))?\s+)*"
    r"(?:var|let)\s+([A-Za-z_][A-Za-z0-9_]*)"
    r"(?:\s*:\s*Bool(?![A-Za-z0-9_?])(?:\s*=\s*(?:true|false|[^;\n]*))?"
    r"|\s*=\s*(?:true|false)\b)"
)
_RE_STATIC_DECL = re.compile(r"\b(?:static|class)\s+(?:var|let)\b")
_RE_PROP_START = re.compile(
    r"^(?:@[A-Za-z_][A-Za-z0-9_.]*(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|private|internal|fileprivate|open|nonisolated|final|lazy|weak|unowned)"
    r"(?:\(\s*(?:set|unsafe)\s*\))?\s+)*"
    r"(?:var|let)\s+[A-Za-z_][A-Za-z0-9_]*\b"
)
_RE_DECL_START = re.compile(
    r"^(?:@|(?:public|private|internal|fileprivate|open|nonisolated|final|static|class|override|mutating|lazy|weak|unowned|indirect)\b|"
    r"(?:var|let|func|init|deinit|subscript|struct|class|actor|enum|protocol|extension|typealias|associatedtype|case)\b)"
)
_RE_OBSERVER = re.compile(r"^(?:didSet|willSet)\b")
_CLASS_MEMBER_KEYWORDS = frozenset({"func", "var", "let", "subscript"})


@dataclass(frozen=True)
class Violation:
    rule: str
    path: str
    line: int
    detail: str


def _blank_keeping_newlines(segment: str) -> str:
    return _RE_NON_NL.sub(" ", segment)


def lex_swift(text: str) -> tuple[str, dict[int, list[str]]]:
    """Mask comments, strings, and extended regexes; return `(masked, line_comments_by_1based_line)`."""
    n = len(text)
    out: list[str] = []
    line_comments: dict[int, list[str]] = {}

    def scan_string(start: int, hashes: int, multiline: bool) -> int:
        quote = '"""' if multiline else '"'
        open_len = hashes + len(quote)
        end_delim = quote + "#" * hashes
        interp = "\\" + "#" * hashes + "("
        out.append(" " * open_len)
        i = start + open_len
        if hashes == 0:
            stop_rx = re.compile(r'\\(?:\(|.)|"""' if multiline else r'\\(?:\(|.)|["\n]', re.S)
        else:
            esc_delim = re.escape(end_delim)
            esc_interp = re.escape(interp)
            esc_raw = re.escape("\\" + "#" * hashes) + r"."
            tail = "" if multiline else r"|\n"
            stop_rx = re.compile(f"{esc_interp}|{esc_raw}|{esc_delim}{tail}", re.S)
        while i < n:
            m = stop_rx.search(text, i)
            if not m:
                out.append(_blank_keeping_newlines(text[i:]))
                return n
            s, e = m.span()
            out.append(_blank_keeping_newlines(text[i:s]))
            tok = m.group(0)
            if tok == "\n":
                return s
            if tok == interp:
                out.append(" " * (len(interp) - 1))
                out.append("(")
                i = scan_code(e, stop_on_close_paren=True)
                continue
            if tok == end_delim:
                out.append(" " * len(end_delim))
                return e
            # Escaped character (including raw escapes like `\#"` and `\#\`).
            out.append(_blank_keeping_newlines(tok))
            i = e
        return n

    def scan_code(start: int, stop_on_close_paren: bool) -> int:
        i = start
        paren_depth = 1 if stop_on_close_paren else 0
        while i < n:
            m = _RE_CODE_TOK.search(text, i)
            if not m:
                out.append(text[i:])
                return n
            s, e = m.span()
            out.append(text[i:s])
            tok = m.group(0)
            if tok == "(":
                out.append("(")
                if stop_on_close_paren:
                    paren_depth += 1
                i = e
            elif tok == ")":
                out.append(")")
                i = e
                if stop_on_close_paren:
                    paren_depth -= 1
                    if paren_depth == 0:
                        return i
            elif tok.startswith("//"):
                ln = text.count("\n", 0, s) + 1
                line_comments.setdefault(ln, []).append(tok)
                out.append(" " * (e - s))
                i = e
            elif tok == "/*":
                depth = 1
                j = e
                while j < n and depth > 0:
                    if text[j] == "/" and j + 1 < n and text[j + 1] == "*":
                        depth += 1
                        j += 2
                    elif text[j] == "*" and j + 1 < n and text[j + 1] == "/":
                        depth -= 1
                        j += 2
                    else:
                        j += 1
                out.append(_blank_keeping_newlines(text[s:j]))
                i = j
            elif m.group(1) is not None:
                # Extended regex literal `#/.../#` (may contain `"`, `//`, `{`, `}`).
                close_delim = "/" + m.group(1)
                k = text.find(close_delim, e)
                if k == -1:
                    out.append(_blank_keeping_newlines(text[s:]))
                    return n
                out.append(_blank_keeping_newlines(text[s : k + len(close_delim)]))
                i = k + len(close_delim)
            else:
                hashes = len(m.group(2))
                multiline = m.group(3) == '"""'
                i = scan_string(s, hashes, multiline)
        return n

    scan_code(0, stop_on_close_paren=False)
    return "".join(out), line_comments


def mask_swift(text: str) -> str:
    return lex_swift(text)[0]


def _is_waived(line_comments: dict[int, list[str]], line_no: int, rule: str) -> bool:
    for ln in (line_no, line_no - 1):
        for comment in line_comments.get(ln, ()):
            m = _RE_WAIVER.search(comment)
            if m and m.group(1) == rule and len(m.group(2).strip()) >= 3:
                return True
    return False


def _line_of(text: str, offset: int) -> int:
    return text.count("\n", 0, offset) + 1


def _find_switch_defaults(
    masked: str, raw_lines: list[str], line_comments: dict[int, list[str]], rel_path: str
) -> list[Violation]:
    hits: list[Violation] = []
    delims: list[str] = []
    at_stmt_start = True
    saw_unknown = False

    for m in _RE_SWITCH_TOK.finditer(masked):
        tok = m.group(0)
        if tok in ("(", "["):
            delims.append(tok)
            at_stmt_start = False
            saw_unknown = False
        elif tok == "{":
            delims.append("{")
            at_stmt_start = True
            saw_unknown = False
        elif tok == "}":
            if delims and delims[-1] == "{":
                delims.pop()
            at_stmt_start = True
            saw_unknown = False
        elif tok == ")":
            if delims and delims[-1] == "(":
                delims.pop()
            at_stmt_start = False
            saw_unknown = False
        elif tok == "]":
            if delims and delims[-1] == "[":
                delims.pop()
            at_stmt_start = False
            saw_unknown = False
        elif tok == "\n":
            at_stmt_start = True
        elif tok == ";":
            at_stmt_start = True
            saw_unknown = False
        elif at_stmt_start and (not delims or delims[-1] == "{"):
            if tok == "@unknown":
                saw_unknown = True
            elif _RE_DEFAULT_TOK.fullmatch(tok):
                if saw_unknown:
                    saw_unknown = False
                else:
                    ln = _line_of(masked, m.start())
                    if not _is_waived(line_comments, ln, "switch_default"):
                        detail = raw_lines[ln - 1].strip() if 0 < ln <= len(raw_lines) else tok
                        hits.append(Violation("switch_default", rel_path, ln, detail))
                at_stmt_start = False
            else:
                at_stmt_start = False
                saw_unknown = False
        else:
            at_stmt_start = False
            saw_unknown = False
    return hits


def _is_computed_accessor_following(masked: str, offset: int) -> bool:
    """Return True if the next non-whitespace token after `offset` is `{` without `didSet`/`willSet`."""
    n = len(masked)
    i = offset
    while i < n and masked[i].isspace():
        i += 1
    if i >= n or masked[i] != "{":
        return False
    j = i + 1
    while j < n and masked[j].isspace():
        j += 1
    return _RE_OBSERVER.match(masked[j:]) is None


def _find_bool_soup(
    masked: str, line_comments: dict[int, list[str]], rel_path: str
) -> list[Violation]:
    hits: list[Violation] = []
    # Stack items: (kind, name, decl_line, body_brace_depth, stored_bool_names)
    type_stack: list[tuple[str, str, int, int, list[str]]] = []
    pending_type: tuple[str, str, int] | None = None
    pending_prop: str | None = None
    brace_depth = paren_depth = bracket_depth = 0
    pos = 0
    n = len(masked)

    def check_stored_bool(stmt: str, after_offset: int) -> None:
        if _RE_STATIC_DECL.search(stmt):
            return
        m_prop = _RE_STORED_BOOL.match(stmt)
        if not m_prop:
            return
        # A property with `=` is always stored (even `= { ... }()`).
        # Without `=`, a following `{` without `didSet`/`willSet` marks a computed property.
        if "=" in stmt or not _is_computed_accessor_following(masked, after_offset):
            type_stack[-1][4].append(m_prop.group(1))

    def handle_segment(seg_start: int, seg_end: int, delim: str) -> None:
        nonlocal pending_type, pending_prop, paren_depth, bracket_depth
        seg = masked[seg_start:seg_end]
        stripped = seg.strip()
        if stripped:
            if type_stack and type_stack[-1][3] == brace_depth and paren_depth == 0 and bracket_depth == 0:
                if pending_prop is not None and not _RE_DECL_START.match(stripped):
                    candidate = f"{pending_prop} {stripped}"
                    pending_prop = None
                else:
                    pending_prop = None
                    candidate = stripped
                if delim == "\n" and candidate.endswith((":", "=")) and _RE_PROP_START.match(candidate):
                    pending_prop = candidate
                else:
                    check_stored_bool(candidate, seg_end)
            else:
                pending_prop = None
            if paren_depth == 0 and bracket_depth == 0:
                m_type = _RE_TYPE_DECL.search(seg)
                if m_type:
                    before = seg[: m_type.start()].strip()
                    kind, name = m_type.group(1), m_type.group(2)
                    if not (kind == "class" and name in _CLASS_MEMBER_KEYWORDS):
                        if _RE_TYPE_PREFIX.match(before):
                            pending_type = (kind, name, _line_of(masked, seg_start + m_type.start()))
        elif delim == "{" and pending_prop is not None and "=" in pending_prop:
            if type_stack and type_stack[-1][3] == brace_depth and paren_depth == 0 and bracket_depth == 0:
                check_stored_bool(pending_prop, seg_end)
            pending_prop = None
        elif delim != "\n":
            pending_prop = None
        for ch in seg:
            if ch == "(":
                paren_depth += 1
            elif ch == ")":
                paren_depth = max(0, paren_depth - 1)
            elif ch == "[":
                bracket_depth += 1
            elif ch == "]":
                bracket_depth = max(0, bracket_depth - 1)

    while pos <= n:
        m = _RE_BOOL_SEG.search(masked, pos)
        if not m:
            handle_segment(pos, n, "")
            break
        delim_pos = m.start()
        delim = m.group(1)
        handle_segment(pos, delim_pos, delim)
        if delim in (";", "{", "}"):
            pending_prop = None
        if delim == "{":
            brace_depth += 1
            if pending_type is not None:
                kind, name, decl_line = pending_type
                type_stack.append((kind, name, decl_line, brace_depth, []))
                pending_type = None
        elif delim == "}":
            if type_stack and type_stack[-1][3] == brace_depth:
                kind, name, decl_line, _, props = type_stack.pop()
                if len(props) > MAX_STORED_BOOLS and not _is_waived(line_comments, decl_line, "bool_soup"):
                    detail = f"{kind} {name} has {len(props)} stored Bool properties: {', '.join(props)}"
                    hits.append(Violation("bool_soup", rel_path, decl_line, detail))
            brace_depth = max(0, brace_depth - 1)
        pos = delim_pos + 1

    return hits


def scan_source(rel_path: str, raw: str) -> list[Violation]:
    raw_lines = raw.splitlines()
    masked, line_comments = lex_swift(raw)
    hits: list[Violation] = []

    if len(raw_lines) > MAX_FILE_LINES and not _is_waived(line_comments, 1, "oversized_file"):
        hits.append(Violation("oversized_file", rel_path, len(raw_lines), f"{len(raw_lines)} lines (limit {MAX_FILE_LINES})"))

    for rule, pattern in (
        ("empty_catch", _RE_EMPTY_CATCH),
        ("force_op", _RE_FORCE_OP),
        ("optional_bool", _RE_OPTIONAL_BOOL),
        ("any_bag", _RE_ANY_BAG),
    ):
        for m in pattern.finditer(masked):
            ln = _line_of(masked, m.start())
            if _is_waived(line_comments, ln, rule):
                continue
            detail = " ".join(raw_lines[ln - 1].split()) if 0 < ln <= len(raw_lines) else m.group(0)
            hits.append(Violation(rule, rel_path, ln, detail))

    hits.extend(_find_switch_defaults(masked, raw_lines, line_comments, rel_path))
    hits.extend(_find_bool_soup(masked, line_comments, rel_path))
    return hits


def _is_skipped_relpath(rel_path: str) -> bool:
    parts = rel_path.split("/")
    if not parts or parts[0] not in SCAN_ROOTS or not parts[-1].endswith(".swift"):
        return True
    return any(seg in SKIP_DIRS or "Tests" in seg for seg in parts[1:-1])


def scan_directory(root: str) -> list[Violation]:
    violations: list[Violation] = []
    for top in SCAN_ROOTS:
        base_top = os.path.join(root, top)
        if os.path.islink(base_top) or not os.path.isdir(base_top):
            continue
        for base, dirs, files in os.walk(base_top):
            dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS and "Tests" not in d)
            for name in sorted(files):
                if not name.endswith(".swift"):
                    continue
                fp = os.path.join(base, name)
                if os.path.islink(fp):
                    continue
                rel = os.path.relpath(fp, root).replace(os.sep, "/")
                with open(fp, encoding="utf-8", errors="replace") as f:
                    violations.extend(scan_source(rel, f.read()))
    return violations


def scan_git_ref(repo_root: str, ref: str) -> list[Violation]:
    listing = subprocess.run(
        ["git", "-C", repo_root, "ls-tree", "--name-only", ref],
        check=True,
        capture_output=True,
        text=True,
    )
    present = [d for d in SCAN_ROOTS if d in set(listing.stdout.splitlines())]
    if not present:
        return []
    archive = subprocess.run(
        ["git", "-C", repo_root, "archive", "--format=tar", ref, "--", *present],
        check=True,
        capture_output=True,
    )
    violations: list[Violation] = []
    with tarfile.open(fileobj=io.BytesIO(archive.stdout), mode="r:") as tf:
        for member in tf.getmembers():
            if not member.isfile():  # skips directories and symlinks
                continue
            rel = member.name.lstrip("./")
            if _is_skipped_relpath(rel):
                continue
            extracted = tf.extractfile(member)
            if extracted is None:
                continue
            text = extracted.read().decode("utf-8", errors="replace")
            violations.extend(scan_source(rel, text))
    return violations


def count_by_rule(violations: list[Violation]) -> dict[str, int]:
    counts = {rule: 0 for rule in RULES}
    for v in violations:
        counts[v.rule] += 1
    return counts


def count_by_rule_and_file(violations: list[Violation]) -> dict[str, dict[str, int]]:
    per: dict[str, dict[str, int]] = {rule: {} for rule in RULES}
    for v in violations:
        per[v.rule][v.path] = per[v.rule].get(v.path, 0) + 1
    return per


def load_budget(path: str) -> dict[str, int]:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    if not isinstance(data, dict):
        raise ValueError(f"{path} must be a JSON object")
    missing = [r for r in RULES if r not in data]
    if missing:
        raise ValueError(f"{path} is missing rules: {', '.join(missing)}")
    return {r: int(data[r]) for r in RULES}


def save_budget(path: str, counts: dict[str, int]) -> None:
    ordered = {r: counts[r] for r in RULES}
    with open(path, "w", encoding="utf-8") as f:
        json.dump(ordered, f, indent=2)
        f.write("\n")


def evaluate(
    repo_root: str,
    budget_path: str,
    against: str | None = None,
    update: bool = False,
    list_rule: str | None = None,
) -> tuple[int, list[str]]:
    lines: list[str] = []
    current = scan_directory(repo_root)
    counts = count_by_rule(current)

    if list_rule is not None:
        selected = [v for v in current if list_rule == "all" or v.rule == list_rule]
        for v in selected:
            lines.append(f"{v.rule}\t{v.path}:{v.line}\t{v.detail}")
        lines.append(f"==> Listed {len(selected)} violation(s)")
        return 0, lines

    if update:
        if not os.path.isfile(budget_path):
            save_budget(budget_path, counts)
            lines.append(f"==> Wrote initial budget to {os.path.relpath(budget_path, repo_root)}: {counts}")
            return 0, lines
        budget = load_budget(budget_path)
        new_budget = {r: min(budget[r], counts[r]) for r in RULES}
        lowered = [f"{r}: {budget[r]} -> {new_budget[r]}" for r in RULES if new_budget[r] < budget[r]]
        if lowered:
            save_budget(budget_path, new_budget)
            lines.append("==> Budget lowered: " + ", ".join(lowered))
        else:
            lines.append("==> Budget unchanged (--update never raises a budget)")
        return 0, lines

    budget = load_budget(budget_path)
    summary = ", ".join(f"{r}={counts[r]}/{budget[r]}" for r in RULES)
    lines.append(f"==> Simplicity counts: {summary}")

    before_violations: list[Violation] | None = None
    before_counts: dict[str, int] | None = None
    base_sha = ""
    if against is not None:
        mb = subprocess.run(
            ["git", "-C", repo_root, "merge-base", against, "HEAD"],
            capture_output=True,
            text=True,
        )
        if mb.returncode != 0:
            lines.append(f"error: no merge base with {against} (fetch it first)")
            return 1, lines
        base_sha = mb.stdout.strip()
        before_violations = scan_git_ref(repo_root, base_sha)
        before_counts = count_by_rule(before_violations)

    failed = False
    for rule in RULES:
        cur = counts[rule]
        bud = budget[rule]
        if before_counts is not None:
            bef = before_counts[rule]
            if cur > bef:
                failed = True
                lines.append(f"error: [{rule}] branch adds {cur - bef} violation(s) ({bef} -> {cur}, budget {bud})")
                lines.append(f"       fix: {RULES[rule]}")
                _append_increased_files(lines, rule, before_violations or [], current)
            elif cur > bud:
                lines.append(f"    note: [{rule}] over budget ({cur} > {bud}), but branch adds none ({bef} -> {cur})")
        elif cur > bud:
            failed = True
            lines.append(f"error: [{rule}] {cur} exceeds budget {bud}")
            lines.append(f"       fix: {RULES[rule]}")

    if failed:
        return 1, lines
    if against is not None:
        lines.append(f"==> Simplicity ratchet passed against {against} (merge-base {base_sha[:8]})")
    else:
        lines.append("==> All simplicity checks within budget")
    return 0, lines


def _append_increased_files(
    lines: list[str], rule: str, before: list[Violation], current: list[Violation]
) -> None:
    bef_files = count_by_rule_and_file(before)[rule]
    cur_files = count_by_rule_and_file(current)[rule]
    grown = sorted(
        ((path, cur_files[path] - bef_files.get(path, 0)) for path in cur_files if cur_files[path] > bef_files.get(path, 0)),
        key=lambda item: (-item[1], item[0]),
    )
    for path, delta in grown[:10]:
        sample = next((v for v in current if v.rule == rule and v.path == path), None)
        loc = f":{sample.line}" if sample else ""
        lines.append(f"       +{delta} in {path}{loc}")


class _SelfTests(unittest.TestCase):
    def _rules(self, code: str, path: str = "AereKeyboard/Sample.swift") -> list[Violation]:
        return scan_source(path, code)

    def _counts(self, code: str, path: str = "AereKeyboard/Sample.swift") -> dict[str, int]:
        return count_by_rule(self._rules(code, path))

    def test_empty_catch_real_vs_comment_and_js_string(self) -> None:
        code = '''
        func f() {
            do { try a() } catch {}
            do { try b() } catch SomeError.foo { /* ignored */ }
            do { try c() } catch {
                logError()
            }
            let js = """
            try { x(); } catch (e) {}
            try { y(); } catch (_) {}
            """
            // catch {}
            doSomething(catch: {})
        }
        '''
        self.assertEqual(self._counts(code)["empty_catch"], 2)

    def test_force_op_ignores_comments_and_strings(self) -> None:
        code = '''
        let a = x as! Int
        let b = try! load()
        let c = x as? Int
        let d = try? load()
        let s = "try! as!"
        // try! as!
        /* nested /* try! */ as! */
        let ok = foo.try != bar
        '''
        self.assertEqual(self._counts(code)["force_op"], 2)

    def test_raw_string_escapes_single_and_multiline(self) -> None:
        code = '''
        let s1 = #"escaped \\#"# try!"#
        let s2 = #"escaped backslash \\#\\"#; let real1 = try! f()
        let s3 = #"""
        inside \\#""" try! as!
        """#
        let real2 = x as! Int
        let s4 = ##"wrong hash \\#" ok \\##"## as! still literal"##
        let real3 = try! g()
        '''
        self.assertEqual(self._counts(code)["force_op"], 3)

    def test_string_interpolation_and_extended_regex_balance(self) -> None:
        code = '''
        func render(_ target: String, _ words: String) -> String {
            let m = target.matches(of: #/https?://[^\\s"'<>]+/#)
            return "![\\(words)](<\\(target.filter { !\"<>\\n\".contains($0) })>)"
        }
        func check() {
            do { try work() } catch {}
        }
        '''
        masked = mask_swift(code)
        self.assertEqual(masked.count("{"), masked.count("}"))
        self.assertEqual(self._counts(code)["empty_catch"], 1)

    def test_optional_bool_all_type_positions(self) -> None:
        code = '''
        struct S {
            var enabled: Bool?
            var normal: Bool = false
            // var commented: Bool?
            let s = "x: Bool?"
            let t: (Bool?) = nil
            let pair: (Int, Bool?) = (1, nil)
            let arr: [Bool?] = []
            let gen: Result<Bool?, Error> = .success(nil)
            func f(flag: Bool?) -> Bool? { return flag }
        }
        '''
        self.assertEqual(self._counts(code)["optional_bool"], 7)

    def test_any_bag_and_waiver_must_be_lexed_comment(self) -> None:
        code = '''
        func f(_ a: [String: Any], _ b: Any, _ c: AnyObject, _ d: any Hashable) {}
        func g(_ ok: [String: Any]) {} // simplicity:allow any_bag — ObjC FFI boundary
        // simplicity:allow any_bag — Codable legacy payload
        let h: [String: Any] = [:]
        func badWaiver(_ z: [String: Any]) {} // simplicity:allow any_bag
        let fake = "// simplicity:allow force_op — not a real comment"
        let leaked = try! f()
        '''
        c = self._counts(code)
        self.assertEqual(c["any_bag"], 3)  # a, b, z
        self.assertEqual(c["force_op"], 1)  # leaked must NOT be waived by string literal

    def test_switch_default_closures_multiline_unknown_and_arg_label(self) -> None:
        code = '''
        func f(_ e: E, _ x: Int) {
            switch e {
            case .a: break
            default: break
            }
            switch e {
            case .a: break
            @unknown default: break
            }
            switch e {
            case .a: break
            @unknown
            default: break
            }
            foo(handler: {
                switch x {
                case 1: break
                default: break
                }
            })
            foo(default: 1, handler: {
                bar(default: 2)
            })
            call(
                default: 42
            )
            // default:
            let s = "default: foo"
            defaults.set(true, forKey: "k")
            defaultBrowserRequestCount += 1
            switch x {
            case 1: break
            default:
                break
            }
        }
        '''
        self.assertEqual(self._counts(code)["switch_default"], 3)

    def test_bool_soup_newlines_and_semicolons(self) -> None:
        code = '''
        struct ComputedNextLine {
            var a = false
            var b: Bool = true
            var c: Bool
            var computed: Bool
            {
                return a
            }
            static let k = true
        }
        struct SingleLine { var a = true; var b = true; var c = true; var d = true }
        struct Soup {
            var a = false
            @Published var b: Bool = true
            private(set) var c = false
            var d: Bool
            {
                didSet { print(d) }
            }
            func helper() {
                let local1 = true
                let local2 = true
                let local3 = true
                let local4 = true
            }
        }
        struct WithClosureInit {
            var a = false
            var b = false
            var c = false
            var d: Bool = { true }()
        }
        struct WrappedClosureInit {
            var a = false
            var b = false
            var c = false
            var d: Bool =
                { true }()
        }
        struct WrappedDoubleBreakClosureInit {
            var a = false
            var b = false
            var c = false
            var d:
                Bool =

                { true }()
        }
        struct WrappedStored {
            var a = true
            var b = true
            var c = true
            var d:
                Bool = true
        }
        struct WrappedEquals {
            var a = true
            var b = true
            var c = true
            var d: Bool =
                true
        }
        struct WrappedComputed {
            var a = true
            var b = true
            var c = true
            var computed:
                Bool {
                return a
            }
        }
        class WithClassMembers {
            class func f() {
                let a = true; let b = true; let c = true; let d = true
            }
            class var computed: Bool {
                let a = true; let b = true; let c = true; let d = true
                return a
            }
            class subscript(i: Int) -> Bool {
                let a = true; let b = true; let c = true; let d = true
                return a
            }
        }
        // simplicity:allow bool_soup — legacy wire flags pending enum migration
        struct Waived {
            var a = false
            var b = false
            var c = false
            var d = false
        }
        '''
        hits = [v for v in self._rules(code) if v.rule == "bool_soup"]
        names = [h.detail.split()[1] for h in hits]
        self.assertEqual(
            names,
            [
                "SingleLine",
                "Soup",
                "WithClosureInit",
                "WrappedClosureInit",
                "WrappedDoubleBreakClosureInit",
                "WrappedStored",
                "WrappedEquals",
            ],
        )

    def test_oversized_file(self) -> None:
        small = "\n".join("let x = 1" for _ in range(800)) + "\n"
        large = "\n".join("let x = 1" for _ in range(801)) + "\n"
        self.assertEqual(self._counts(small)["oversized_file"], 0)
        self.assertEqual(self._counts(large)["oversized_file"], 1)

    def test_against_ratchet_and_update_in_git_repo(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            env = {
                **os.environ,
                "GIT_AUTHOR_NAME": "Test",
                "GIT_AUTHOR_EMAIL": "test@example.invalid",
                "GIT_COMMITTER_NAME": "Test",
                "GIT_COMMITTER_EMAIL": "test@example.invalid",
            }
            def git(*args: str) -> None:
                subprocess.run(["git", "-C", tmp, *args], check=True, capture_output=True, env=env)

            os.makedirs(os.path.join(tmp, "AereKeyboard"), exist_ok=True)
            os.makedirs(os.path.join(tmp, "tools"), exist_ok=True)
            sample = os.path.join(tmp, "AereKeyboard", "App.swift")
            budget = os.path.join(tmp, "tools", "simplicity-budget.json")
            with open(sample, "w", encoding="utf-8") as f:
                f.write("func a() { do { try x() } catch {} }\n")
            save_budget(budget, {r: (1 if r == "empty_catch" else 0) for r in RULES})

            git("init", "-b", "main")
            git("add", ".")
            git("commit", "-m", "base")

            # Clean branch passes --against=main
            code, _ = evaluate(tmp, budget, against="main")
            self.assertEqual(code, 0)

            # Adding 1 new violation fails --against=main
            with open(sample, "a", encoding="utf-8") as f:
                f.write("func b() { do { try y() } catch {} }\n")
            code, out = evaluate(tmp, budget, against="main")
            self.assertEqual(code, 1)
            self.assertTrue(any("empty_catch" in line and "branch adds 1" in line for line in out))

            # Removing violation passes and --update lowers budget (never raises)
            with open(sample, "w", encoding="utf-8") as f:
                f.write("func a() {}\n")
            code, _ = evaluate(tmp, budget, update=True)
            self.assertEqual(code, 0)
            self.assertEqual(load_budget(budget)["empty_catch"], 0)

            # --update never raises budget back up
            with open(sample, "w", encoding="utf-8") as f:
                f.write("func a() { do { try x() } catch {} }\n")
            evaluate(tmp, budget, update=True)
            self.assertEqual(load_budget(budget)["empty_catch"], 0)


def run_self_tests() -> int:
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(_SelfTests)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    return 0 if result.wasSuccessful() else 1


def main(argv: list[str]) -> int:
    update = False
    against: str | None = None
    list_rule: str | None = None

    if len(argv) == 1:
        pass
    elif argv[1] == "--self-test" and len(argv) == 2:
        return run_self_tests()
    elif argv[1] == "--update" and len(argv) == 2:
        update = True
    elif argv[1].startswith("--against=") and len(argv) == 2:
        against = argv[1].split("=", 1)[1]
        if not against:
            print("error: --against requires a ref", file=sys.stderr)
            return 64
    elif argv[1] == "--list" and len(argv) in (2, 3):
        list_rule = argv[2] if len(argv) == 3 else "all"
        if list_rule != "all" and list_rule not in RULES:
            print(f"error: unknown rule '{list_rule}'. Choices: {', '.join(RULES)}", file=sys.stderr)
            return 64
    else:
        print(
            "usage: check-simplicity.py [--update | --against=<ref> | --list [rule] | --self-test]",
            file=sys.stderr,
        )
        return 64

    code, lines = evaluate(ROOT, BUDGET_FILE, against=against, update=update, list_rule=list_rule)
    stream = sys.stderr if code != 0 else sys.stdout
    for line in lines:
        print(line, file=stream if line.startswith("error:") or line.startswith("       ") else sys.stdout)
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv))
