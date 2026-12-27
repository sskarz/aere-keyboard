#!/usr/bin/env python3
"""Builds AereKeyboard/Resources/names.kbnames: common names a swipe can type that en_US.kbdict lacks (AereKeyboard/SwipeWords.swift
has the file's layout). The same downloads always give the same file.

  python3 -I tools/build_swipe_names.py <folder with the downloads> [--count 20000] [--out <file>] [--list <text file>]

The downloads, all in the public domain (THIRD_PARTY_NOTICES.md), about 20 MB; none of them is in the repo:
  https://www2.census.gov/topics/genealogy/2020surnames/Names2020_FirstNames_Sex.xlsx
  https://www2.census.gov/topics/genealogy/2020surnames/Names2020_LastNames_RaceHispanic.xlsx
  https://raw.githubusercontent.com/nvkelso/natural-earth-vector/master/geojson/ne_10m_populated_places_simple.geojson
  https://raw.githubusercontent.com/nvkelso/natural-earth-vector/master/geojson/ne_110m_admin_0_countries.geojson

Only a name and how many people have it are read; of a place, its name and its population.
"""
import argparse, hashlib, json, math, re, struct, unicodedata, zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SHA256 = {
    "Names2020_FirstNames_Sex.xlsx": "b763374b9b0ea4a9496f8563721312e8572e5a45136d34244db9ffba666c3326",
    "Names2020_LastNames_RaceHispanic.xlsx": "2e773c7edd934bb340b09be46e5d991b74a65cd63f547c94f80b6e233db462b3",
    "ne_10m_populated_places_simple.geojson": "fd3fa867a320cbd5c5b6bb5bc550afeec2939fb2cef688e508007282a55ac42f",
    "ne_110m_admin_0_countries.geojson": "6866c877d39cba9c357620878839b336d569f8c662d3cfab4cb1dbe2d39c977f",
}
MAGIC, VERSION, RARITY_STEP = 0x4E534541, 1, 0.05

# People are called by their first name more than by their last, and a city is named less often than people live in it, above
# all one far from where English is spoken.
LAST_NAME_SHARE = 0.5
PLACE_SHARE, NEAR_PLACE_SHARE = 0.01, 0.1
NEAR = {"USA", "GBR", "CAN", "AUS", "NZL", "IRL"}
MIN_LETTERS, MAX_LETTERS = 3, 20

# The Census writes ONEILL and MACDONALD. "Mc" is always followed by a capital; O' and Mac only in these (Ochoa and Macias are
# whole names), and a few first names are mostly written with a second capital.
O_NAMES = """bannon beirne boyle brian brien bryan bryant byrne callaghan connell conner connor day dea donnell donoghue donovan
dowd driscoll dwyer farrell flaherty flanagan flynn gara gorman grady hagan hanlon hara hare hearn herron keefe keeffe kelley
kelly laughlin leary loughlin mahony mahoney malley mara meara neal neil neill quinn regan reilly riley rourke shaughnessy shea
steen sullivan toole""".split()
O_NAMES.remove("steen")  # Osteen
O_NAMES.remove("day")  # Oday is a first name too
MAC_NAMES = """arthur aulay beth callum cormack donald donnell dougal dougall duff farland farlane gillivray gregor innes innis
intosh intyre isaac iver kay kinnon lachlan laren lean leish lellan leod millan nab namara naughton neil neill nicol phail
pherson quarrie rae ritchie tavish vicar williams""".split()
SECOND_CAPITAL = """DeAndre DeAngelo DeJuan DeMarcus DeSean DeShaun DeShawn DiAngelo DiMaggio DuBois JoAnn JoAnne LaShawn LaTonya
LeAnn LeAnne LeBron LeRoy MaryAnn MaryBeth MaryEllen MaryJane MaryJo MaryLou RaeAnn VanDyke""".split()
CASED = {n.upper(): n for n in SECOND_CAPITAL}
CASED.update({("O" + n).upper(): "O'" + n.capitalize() for n in O_NAMES})
CASED.update({("Mac" + n).upper(): "Mac" + n.capitalize() for n in MAC_NAMES})

# Words of the places' names that aren't names.
NOT_NAMES = set("""and da das de del den der di do dos du el en es et la las le les los of san santa santo sao st saint the
city north south east west upper lower new old nova novo nuevo port""".split())
# Ordinary words the dictionary happens to lack: as a name they would come out with a capital.
WORDS = set("""alt analyse anon bravo centre chai dang fora gammon gay grey grizzle jam largo loo looney meta mote mull nutter
ream shuck spry swank tamale tha tingle tun whittle wiener yon""".split())
# Slips the keyboard corrects when they are tapped (`TextPredictionEngine.unconditionalFixes`).
TYPOS = set("grammer noone".split())
# Slips on the Census forms that no rule below finds: a misspelt Christopher, two names run together.
SLIPS = set("chistopher markanthony".split())
# Names left out because of what else they mean.
VULGAR = set("coons fagg kaka negro poon puta raper semen titsworth".split())


def is_slip(key):
    """"Jjesus", "Willliam" and "Lopezlopez": slips on the forms. Lluvia, Nneka and Shanshan are names."""
    half = len(key) // 2
    return (key[0] == key[1] and key[0] not in "aeiouln" or re.search(r"(.)\1\1", key) is not None
            or half >= 5 and key[:half] == key[half:] or key in SLIPS or key in TYPOS)


def rows(path):
    """(name, count) of a Census table: column A is the name, column C the count."""
    book = zipfile.ZipFile(path)
    strings = [re.sub(r"<[^>]+>", "", s) for s in re.findall(r"<si>(.*?)</si>", book.read("xl/sharedStrings.xml").decode(), re.S)]
    sheet = book.read("xl/worksheets/sheet1.xml").decode()
    for name, count in re.findall(r'<c r="A\d+"[^>]* t="s"[^>]*><v>(\d+)</v></c><c r="B\d+"[^>]*><v>\d+</v></c>'
                                  r'<c r="C\d+"[^>]*><v>(\d+)</v></c>', sheet):
        yield strings[int(name)].strip(), int(count)


def letters(word):
    """What a finger swipes: a-z, or None for a word with anything else (`SwipeWordTable.letters`)."""
    special = {"ß": "s", "æ": "a", "œ": "o", "ø": "o", "ł": "l", "đ": "d", "ı": "i"}
    out = ""
    for ch in unicodedata.normalize("NFC", word).lower():
        if ch in "'’-":
            continue
        ch = special.get(ch, unicodedata.normalize("NFD", ch)[0])
        if not "a" <= ch <= "z":
            return None
        out += ch
    return out


def written(name):
    if name in CASED:
        return CASED[name]
    if name.startswith("MC") and len(name) > 4:
        return "Mc" + name[2:].capitalize()
    return name.capitalize()


def dictionary(path):
    """The letters of every word of the kbdict, and of those it marks as possibly offensive."""
    data = path.read_bytes()
    count, = struct.unpack_from("<I", data, 8)
    section = lambda i: struct.unpack_from("<II", data, 48 + 8 * i)[0]
    offsets = struct.unpack_from(f"<{count + 1}I", data, section(0))
    blob, flags = section(1), data[section(3):section(3) + count]
    words = [data[blob + offsets[i]:blob + offsets[i + 1]].decode().replace("'", "") for i in range(count)]
    return set(words), {w for w, f in zip(words, flags) if f & 1}


def collect(folder):
    """Written form -> how often it may be meant (people, weighted)."""
    counts = {}
    def add(word, count):
        counts[word] = counts.get(word, 0) + count
    for name, count in rows(folder / "Names2020_FirstNames_Sex.xlsx"):
        add(written(name), count)
    for name, count in rows(folder / "Names2020_LastNames_RaceHispanic.xlsx"):
        add(written(name), count * LAST_NAME_SHARE)
    places = {}
    def place(name, people, share):
        for word in re.split(r"[\s,/().]+", name or ""):
            # No scraps of three letters ("Itu", "Oyo"): too near ordinary words.
            # Nor the first half of "Mazar-e Sharif".
            if len(word) > 3 and word[0].isupper() and word.lower() not in NOT_NAMES and not re.search(r"-.{0,2}$", word):
                places[word] = max(places.get(word, 0), people * share)
    for f in json.loads((folder / "ne_10m_populated_places_simple.geojson").read_text())["features"]:
        p = f["properties"]
        place(p["nameascii"], p["pop_max"], NEAR_PLACE_SHARE if p["adm0_a3"] in NEAR else PLACE_SHARE)
    for f in json.loads((folder / "ne_110m_admin_0_countries.geojson").read_text())["features"]:
        place(f["properties"]["NAME_EN"], f["properties"]["POP_EST"], PLACE_SHARE)
    for word, count in places.items():
        add(word, count)
    return counts


def choose(counts, known):
    """The names to keep, commonest first: one spelling for each run of letters, the commonest."""
    best = {}
    for word, count in counts.items():
        key = letters(word)
        if not key or not MIN_LETTERS <= len(key) <= MAX_LETTERS or key in known or key in WORDS or key in VULGAR or count <= 0:
            continue
        if is_slip(key):
            continue
        total, top, spelling = best.get(key, (0, 0, ""))
        # Written alike but for a capital or an accent: one entry, with everyone's count.
        best[key] = (total + count,) + max((top, spelling), (count, word))
    return sorted(((total, key, spelling) for key, (total, _, spelling) in best.items()), key=lambda e: (-e[0], e[1]))


def table(names):
    top = max(count for count, _, _ in names)
    entries = sorted(((ord(k[0]) - 97) * 26 + ord(k[-1]) - 97, len(k), k, w, min(255, round(math.log(top / c) / RARITY_STEP)))
                     for c, k, w in names)
    bucket_words, bucket_letters = [0] * 677, [0] * 677
    spelled, offsets, spellings = [], [0], b""
    for i, (bucket, size, key, word, _) in enumerate(entries):
        bucket_words[bucket + 1] += 1
        bucket_letters[bucket + 1] += size
        if word != key.capitalize():
            spelled.append(i)
            spellings += word.encode()
            offsets.append(len(spellings))
    for b in range(676):
        bucket_words[b + 1] += bucket_words[b]
        bucket_letters[b + 1] += bucket_letters[b]
    integers = [MAGIC, VERSION, len(entries), len(spelled)] + bucket_words + bucket_letters + spelled + offsets
    return (struct.pack(f"<{len(integers)}I", *integers) + bytes(e[1] for e in entries) + bytes(e[4] for e in entries)
            + "".join(e[2] for e in entries).encode() + spellings)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("folder", type=Path)
    ap.add_argument("--count", type=int, default=20000)
    ap.add_argument("--dictionary", type=Path, default=REPO / "AereKeyboard/Resources/en_US.kbdict")
    ap.add_argument("--out", type=Path, default=REPO / "AereKeyboard/Resources/names.kbnames")
    ap.add_argument("--list", type=Path, help="also write the names as text, commonest first, to look through")
    a = ap.parse_args()
    for name, expected in SHA256.items():
        found = hashlib.sha256((a.folder / name).read_bytes()).hexdigest()
        if found != expected:
            raise SystemExit(f"{name} isn't the file this list was made from ({found})")
    known, _ = dictionary(a.dictionary)
    names = choose(collect(a.folder), known)
    print(f"{len(names)} names the dictionary lacks; the {min(a.count, len(names))} commonest go in")
    names = names[:a.count]
    data = table(names)
    a.out.write_bytes(data)
    if a.list:
        a.list.write_text("".join(f"{word}\t{round(count)}\n" for count, _, word in names))
    print(f"{a.out} {len(data)} bytes, sha256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
