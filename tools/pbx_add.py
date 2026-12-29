#!/usr/bin/env python3
"""Register new source/resource files in Aere.xcodeproj/project.pbxproj (the project has no synchronized folders).

Usage:
  python3 -I tools/pbx_add.py --prefix AA10 Shared/HeldDictation.swift --targets Aere AereKeyboard AereKeyboardTests
  python3 -I tools/pbx_add.py --prefix AA10 AereKeyboard/Foo.swift            # default target: the folder's own target
  python3 -I tools/pbx_add.py --prefix AA10 --resource AereKeyboard/Resources/x.bin --targets AereKeyboard
  python3 -I tools/pbx_add.py --prefix AA40 --also AereKeyboard/SpokenSymbols.swift --targets Aere
                                       # an existing file joins more targets (its file reference is reused)

Each workstream uses its own 4-hex-digit --prefix so IDs never collide when branches merge.
The file goes into the PBXGroup whose `path` is the file's top folder (Shared, Aere, AereKeyboard,
AereKeyboardTests, AereKeyboardUITests, AereWidgets); a deeper path is kept as the reference's relative path.
Idempotent: a path already referenced is skipped.
"""
import argparse, hashlib, re, sys
from pathlib import Path

PROJ = Path(__file__).resolve().parent.parent / "Aere.xcodeproj" / "project.pbxproj"
DEFAULT_TARGET = {"Aere": "Aere", "AereKeyboard": "AereKeyboard", "AereKeyboardTests": "AereKeyboardTests",
                  "AereKeyboardUITests": "AereKeyboardUITests", "AereWidgets": "AereWidgets", "Shared": None}
FILETYPES = {".swift": "sourcecode.swift", ".json": "text.json", ".bin": "archive.macbinary", ".txt": "text",
             ".mlmodelc": "folder", ".plist": "text.plist.xml", ".xcstrings": "text.json.xcstrings",
             ".strings": "text.plist.strings", ".png": "image.png", ".kbdict": "file",
             ".letters": "file", ".tsv": "text"}

def ident(prefix, path, kind):
    h = hashlib.sha1(f"{path}|{kind}".encode()).hexdigest().upper()
    return (prefix.upper() + h)[:24]

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--prefix", required=True)
    ap.add_argument("--targets", nargs="*")
    ap.add_argument("--resource", action="store_true")
    ap.add_argument("--also", action="store_true", help="the file is already referenced: add it to --targets too")
    ap.add_argument("paths", nargs="+")
    a = ap.parse_args()
    if not re.fullmatch(r"[0-9A-Fa-f]{4}", a.prefix):
        sys.exit("--prefix must be 4 hex digits")
    text = PROJ.read_text()
    for path in a.paths:
        top, _, rel = path.partition("/")
        if top not in DEFAULT_TARGET or not rel:
            sys.exit(f"{path}: must start with one of {list(DEFAULT_TARGET)}")
        name = Path(path).name
        existing = re.search(rf"\t\t([0-9A-Z]{{24}}) /\* [^*\n]+ \*/ = \{{isa = PBXFileReference;[^\n]*path = \"?{re.escape(rel)}\"?;", text)
        targets = a.targets or ([DEFAULT_TARGET[top]] if DEFAULT_TARGET[top] else None)
        if existing and not a.also:
            print(f"skip (already referenced): {path}"); continue
        if a.also and not existing:
            sys.exit(f"{path}: --also needs a file that is already referenced")
        if not targets:
            sys.exit(f"{path}: give --targets for Shared files")
        if existing:
            ref = existing.group(1)
        else:
            ftype = FILETYPES.get(Path(path).suffix, "file")
            ref = ident(a.prefix, path, "ref")
            q = f'"{rel}"' if re.search(r"[^A-Za-z0-9_./-]", rel) else rel
            text = text.replace("/* End PBXFileReference section */",
                f"\t\t{ref} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {ftype}; path = {q}; sourceTree = \"<group>\"; }};\n/* End PBXFileReference section */", 1)
            # group whose path is the top folder
            m = re.search(r"(\t\t[0-9A-Z]{24} /\* [^*\n]+ \*/ = \{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = \(\n)((?:\t\t\t\t[^\n]*\n)*?)(\t\t\t\);\n\t\t\tpath = " + re.escape(top) + r";)", text)
            if not m:
                sys.exit(f"no PBXGroup with path {top}")
            text = text[:m.end(2)] + f"\t\t\t\t{ref} /* {name} */,\n" + text[m.end(2):]
        for t in targets:
            blocks = re.findall(r"\t\t[0-9A-Z]{24} /\* [^*\n]+ \*/ = \{\n\t\t\tisa = PBXNativeTarget;.*?\n\t\t\};", text, re.S)
            blk = next((b for b in blocks if re.search(rf"\n\t\t\tname = {re.escape(t)};", b)), None)
            if not blk:
                sys.exit(f"no target {t}")
            kind = "Resources" if a.resource else "Sources"
            pm = re.search(r"([0-9A-Z]{24}) /\* " + kind + r" \*/", blk)
            phase = pm.group(1)
            ph_block = re.search(rf"\t\t{phase} /\* {kind} \*/ = \{{.*?\n\t\t\}};", text, re.S).group(0)
            # Already a member of this target (a build file in its phase pointing at this reference)?
            in_phase = re.findall(r"([0-9A-Z]{24}) /\* " + re.escape(name) + rf" in {kind} \*/,", ph_block)
            if any(re.search(rf"\t\t{b} /\* [^\n]*fileRef = {ref} ", text) for b in in_phase):
                print(f"skip (already in {t}): {path}"); continue
            bf = ident(a.prefix, path + "|" + t, "build")
            text = text.replace("/* End PBXBuildFile section */",
                f"\t\t{bf} /* {name} in {kind} */ = {{isa = PBXBuildFile; fileRef = {ref} /* {name} */; }};\n/* End PBXBuildFile section */", 1)
            ph = re.search(rf"(\t\t{phase} /\* {kind} \*/ = \{{.*?files = \(\n)", text, re.S)
            text = text[:ph.end()] + f"\t\t\t\t{bf} /* {name} in {kind} */,\n" + text[ph.end():]
        print(f"{'also' if existing else 'added'} {path} -> {', '.join(targets)}")
    PROJ.write_text(text)

if __name__ == "__main__":
    main()
