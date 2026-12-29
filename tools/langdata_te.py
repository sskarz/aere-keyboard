"""Telugu typed in English letters: everything the Telugu word model needs beyond langdata_common.py.

Most people type Telugu in Latin letters, with no standard spelling: vowel length is written or not (repu, repoo), a
dental t is "t" or "th" (vastanu, vasthanu), a final u is dropped (chestunnav, chestunnavu). No free corpus of real
chats in these spellings exists under a licence we accept, and the one large romanized corpus (IndicTalk) is written
in an office register. So the everyday words come from our own text, in three steps:

1. A canonical notation (vowel length and consonant class marked): long vowels doubled; t d dental, T D N L
   retroflex; c = "ch"; S = "sh"; (x) often dropped; _word an English word.
2. `Renderer`: writes a canonical sentence in the spellings people use. One sentence keeps one habit, like a person.
3. Sources in that notation: tools/langdata/te.chat.txt (our sentences), the verb table below with its endings
   (`verb_forms`, `generated_sentences`), and Telugu script (MASSIVE, Tatoeba) through `from_script`.

`sound_key` maps spellings of one word to one key ("vastanu", "vasthaanu", "wastaanu"). AereKeyboard/TeluguSpelling.swift
is its Swift twin: change both (AereKeyboardTests/Fixtures/telugu-sound-keys.tsv holds pairs both are tested against).
Build-time only; never ships.
"""

import itertools
import random
import re

# ---- Sound key ------------------------------------------------------------------------------------------------------

_ASPIRATES = {"b": "b", "g": "g", "k": "k", "j": "j", "t": "t", "d": "d", "p": "p"}


def sound_key(word):
    """The spelling-independent key of a romanized word. Lowercase input; anything but a-z is ignored."""
    s = [c for c in word.lower() if "a" <= c <= "z"]
    out = []
    i = 0
    n = len(s)
    while i < n:
        c = s[i]
        nxt = s[i + 1] if i + 1 < n else ""
        # consonant digraphs
        if c == "c" and nxt == "h":
            i += 2
            while i < n and s[i] == "h":
                i += 1
            c = "c"
        elif c == "s" and nxt == "h":
            i += 2
            c = "s"
        elif c in _ASPIRATES and nxt == "h":
            i += 2
            c = _ASPIRATES[c]
        else:
            i += 1
            if c == "w":
                c = "v"
            elif c == "z":
                c = "j"
            elif c == "q":
                c = "k"
            elif c == "e" and nxt == "e":
                i += 1
                c = "i"
            elif c == "o" and nxt == "o":
                i += 1
                c = "u"
            elif c == "y" and (nxt == "" or nxt not in "aeouy") and out and out[-1] == "a" and s[i - 2] != "y":
                c = "i"  # ay, ayi -> ai
        if out and out[-1] == c:
            continue  # doubled letters, long vowels
        out.append(c)
    k = "".join(out)
    if len(k) > 2 and k[0] == "y" and k[1] in "ei":
        k = k[1:]      # yela -> ela
    elif len(k) > 2 and k[0] == "v" and k[1] in "ou":
        k = k[1:]      # vokati -> okati, vundi -> undi
    if len(k) > 4 and k[-1] == "u":
        k = k[:-1]     # vastanu -> vastan, chestunnavu -> cestunav
    return k


# ---- Spelling variants ---------------------------------------------------------------------------------------------

# Whole words whose usual spelling the rules don't give: canonical -> {spelling: weight}.
LEXICAL = {
    "nuvvu": {"nuvvu": 62, "nuvu": 14, "nuv": 9, "nv": 7, "nuvv": 3},
    "eemiTi": {"enti": 60, "emiti": 25, "yenti": 10, "emti": 3},
    "enti": {"enti": 78, "yenti": 12, "yenti": 6, "enty": 2},
    "avunu": {"avunu": 58, "avnu": 34, "avunuu": 1, "aunu": 3},
    "avunaa": {"avuna": 66, "avna": 24, "avunaa": 8},
    "kaadu": {"kadu": 58, "kaadu": 32, "kadhu": 6, "kaadhu": 3},
    "kaani": {"kani": 62, "kaani": 30, "kaane": 1, "kane": 1},
    "kadaa": {"kada": 62, "kadaa": 6, "kadha": 22, "kda": 4, "kadhaa": 2},
    "sare": {"sare": 84, "sarey": 8, "saree": 2, "sari": 3},
    "raa": {"ra": 93, "raa": 7},
    "anTee": {"ante": 86, "antey": 6, "anthe": 6},
    "antee": {"anthe": 62, "ante": 28, "anthey": 4, "antey": 3},
    "telusu": {"telusu": 68, "thelusu": 24, "telsu": 7},
    "teliidu": {"telidu": 60, "theliyadu": 14, "thelidu": 14, "teleedu": 6, "teledu": 5},
    "teliyadu": {"teliyadu": 66, "theliyadu": 28, "teliyadhu": 5},
    "baagundi": {"bagundi": 74, "baagundi": 13, "bagundhi": 8, "bagundhii": 0.2, "bavundi": 3, "bagndi": 1},
    "paravaaleedu": {"paravaledu": 70, "paravaledhu": 20, "paravaaledu": 10},
    "parvaaleedu": {"parvaledu": 70, "parvaledhu": 18, "parvaaledu": 8, "parledu": 5},
    "konceem": {"konchem": 88, "koncham": 9, "konchm": 3},
    "koncem": {"konchem": 88, "koncham": 9, "konchm": 3},
    "ippuDu": {"ippudu": 68, "ipudu": 20, "ippdu": 4, "ipdu": 6},
    "eppuDu": {"eppudu": 68, "epudu": 20, "yeppudu": 5, "epdu": 5},
    "appuDu": {"appudu": 74, "apudu": 20, "apdu": 4},
    "taravaata": {"taravata": 40, "tarvata": 22, "tharvata": 18, "tharuvatha": 8, "taruvata": 6, "tharavatha": 6},
    "tarvaata": {"tarvata": 50, "tharvata": 30, "tharvatha": 20},
    "naanna": {"nanna": 80, "naanna": 18},
    "manci": {"manchi": 94, "manchii": 1, "manche": 1},
    "miiru": {"meeru": 86, "miru": 12, "meru": 2},
    "nii": {"nee": 74, "ni": 24, "nii": 1},
    "mii": {"mee": 78, "mi": 20, "mii": 1},
    "niiku": {"neeku": 70, "niku": 26, "neku": 4},
    "miiku": {"meeku": 76, "miku": 20, "meku": 3},
    "ii": {"ee": 76, "e": 18, "i": 5},
    "iirooju": {"eeroju": 58, "eroju": 24, "iroju": 8, "ee_roju": 0},
    "baabu": {"babu": 88, "baabu": 11},
    "caalaa": {"chala": 72, "chaala": 20, "chalaa": 4, "chaalaa": 2, "chla": 2},
    "inkaa": {"inka": 92, "inkaa": 6, "enka": 1},
    "inTi": {"inti": 98},
    "_haa": {"haa": 60, "ha": 30, "haan": 5},
    "ayyoo": {"ayyo": 88, "ayyoo": 5, "aiyo": 3, "ayoo": 2},
    "tee": {"te": 90, "thee": 5, "tey": 5},
    "too": {"to": 52, "tho": 46, "thoo": 1},
    "loo": {"lo": 97, "loo": 2},
    "bhai": {"bhai": 90, "bai": 6},
    "andi": {"andi": 60, "andhi": 20, "anindi": 15},
    "anDi": {"andi": 97, "andee": 1},
    "mari": {"mari": 82, "mare": 6, "mary": 1, "marii": 1},
    "maamaa": {"mama": 90, "maama": 9},
    "maava": {"mava": 78, "maava": 20, "mawa": 14},
    "baava": {"bava": 86, "baava": 13},
    "okkaTi": {"okati": 78, "okkati": 18, "okti": 4},
    "okaTi": {"okati": 86, "okti": 5, "vokati": 5},
}

VOWELS = ["aa", "ii", "uu", "ee", "oo", "ai", "au", "a", "i", "u", "e", "o"]
_PARSE = re.compile(r"\(|\)|aa|ii|uu|ee|oo|ai|au|[aiueo]|kh|gh|ch|jh|Th|Dh|th|dh|ph|bh|[kgcjTDNtdnpbmyrlvSshLH]")


class Renderer:
    """Writes canonical words in people's spellings. `style()` draws one person's habits."""

    def __init__(self, seed):
        self.r = random.Random(seed)
        self.cache = {}

    def style(self):
        r = self.r
        long_ = r.random() < 0.22                 # writes long vowels
        return {
            "long": long_,
            "th": r.random() < (0.75 if long_ else 0.42),    # dental t as th
            "dh": r.random() < (0.45 if long_ else 0.13),    # dental d as dh
            "ee": r.random() < (0.85 if long_ else 0.5),     # long i as ee
            "oo": r.random() < (0.75 if long_ else 0.28),    # long u as oo
            "y": r.random() < 0.10,                          # yela, yenduku
            "w": r.random() < 0.05,
            "drop": r.random() < 0.55,                       # final (u), (nu)
            "single": r.random() < 0.10,                     # doubled consonants written once
            "sh": r.random() < 0.55,                         # sh for S after a vowel, else s
        }

    def word(self, w, st):
        """One spelling of the canonical word `w` in style `st`."""
        r = self.r
        if w.startswith("_"):
            if w in LEXICAL:
                return self._pick(LEXICAL[w])
            return w[1:]
        if w in LEXICAL and r.random() < 0.9:
            return self._pick(LEXICAL[w])
        # (x) groups
        while "(" in w:
            a, b = w.index("("), w.index(")")
            w = w[:a] + ("" if st["drop"] else w[a + 1:b]) + w[b + 1:]
        p = _PARSE.findall(w)
        out = []
        n = len(p)
        i = 0
        while i < n:
            u = p[i]
            nxt = p[i + 1] if i + 1 < n else ""
            first, last = i == 0, i == n - 1
            double = nxt == u and u not in VOWELS
            if double:
                i += 1
                nxt = p[i + 1] if i + 1 < n else ""
            out.append(self._unit(u, double, first, last, nxt, p[i - 1] if i and not double else (p[i - 2] if i > 1 else ""), st))
            i += 1
        return "".join(out)

    def _pick(self, d):
        x = self.r.random() * sum(d.values())
        for k, v in d.items():
            x -= v
            if x <= 0:
                return k
        return next(iter(d))

    def _unit(self, u, double, first, last, nxt, prev, st):
        r = self.r.random
        if u in VOWELS:
            if u == "aa":
                if last:
                    return "aa" if st["long"] and r() < 0.15 else "a"
                return "aa" if (st["long"] and r() < 0.72) or r() < 0.02 else "a"
            if u == "ii":
                if last:
                    return "i" if r() < 0.55 else "ee"
                return "ee" if st["ee"] and r() < 0.9 else "i"
            if u == "uu":
                return "oo" if (st["oo"] and r() < 0.85) or (first and r() < 0.6) else "u"
            if u in ("ee", "e"):
                y = "y" if first and st["y"] and r() < 0.8 else ""
                if u == "ee" and st["long"] and not last and r() < 0.12:
                    return y + "ee"
                if last and r() < 0.05:
                    return "ey"
                return y + "e"
            if u in ("oo", "o"):
                v = "v" if first and r() < 0.03 else ""
                return v + ("oo" if u == "oo" and st["long"] and r() < 0.12 else "o")
            if u == "ai":
                return "ai" if r() < 0.88 else "ay"
            if u == "au":
                return "au" if r() < 0.85 else "ow"
            return u
        if u == "t":
            if double:
                return ("tth" if r() < 0.25 else "th") if st["th"] or r() < 0.35 else ("tt" if r() < 0.85 else "t")
            if prev == "n" and last is False and r() < 0.25:
                return "th"  # entha, anthe
            return "th" if st["th"] and r() < 0.92 else "t"
        if u == "d":
            h = st["dh"] and r() < (0.45 if first else 0.8)
            if double:
                return "d" if st["single"] and r() < 0.6 else ("ddh" if h else "dd")
            return "dh" if h else "d"
        if u == "T" or u == "D":
            c = u.lower()
            return c if not double or (st["single"] and r() < 0.7) else c + c
        if u in ("Th", "Dh"):
            return u.lower() if r() < 0.7 else u[0].lower()
        if u == "N":
            return "n" if not double or r() < 0.2 else "nn"
        if u == "L":
            return "l" if not double or r() < 0.15 else "ll"
        if u == "c":
            if double:
                x = r()
                return "ch" if x < 0.60 or st["single"] else ("cch" if x < 0.97 else "chch")
            return "ch"
        if u == "ch":
            return "ch"
        if u == "S":
            return "sh" if st["sh"] else "s"
        if u == "v":
            if st["w"] and r() < 0.8:
                return "w" if not double else "ww"
            return "v" if not double or (st["single"] and r() < 0.7) else "vv"
        if u in ("bh", "gh", "kh", "jh", "dh", "th", "ph"):
            return u if r() < 0.82 else u[0]
        if u == "H":
            return "h"
        if double:
            return u if st["single"] and r() < 0.7 else u + u
        return u

    def sentence(self, canon, st=None):
        st = st or self.style()
        out = []
        for w in canon.split():
            if "|" in w:
                w = self.r.choice(w.split("|"))
            out.append(self.word(w, st))
        return " ".join(x for x in out if x)


def read_chat(path):
    """(weight, canonical sentence) of a te.chat.txt file."""
    out = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            m = re.match(r"^(\d+)\s+(.*)$", line)
            out.append((int(m.group(1)), m.group(2)) if m else (1, line))
    return out


# ---- Verbs ----------------------------------------------------------------------------------------------------------
# name: (durative, past, past 3rd person, conjunctive, negative base, obligative, imperative, let's, weight, things said with it)
# ceey "do": ceest-unnaa(nu), ceeS-aa(nu), ceesindi, ceesi, ceyya-ku, ceyy-aali, ceyyi, cedd-aam(u).

VERBS = [
    ("ceest", "ceeS", "ceesindi", "ceesi", "ceyya", "ceyyaali", "ceyyi", "cedd", 12,
     "pani|_work|_call|_message|vanTa|_help|adi|idi|_order|_try|_book|_enjoy|_party|_shopping|_use|_check|_wait|_start|_complete|snaanam|bhoojanam"),
    ("vast", "vacc", "vaccindi", "vacci", "raa", "raavaali", "raa", "vadd", 12, "inTiki|ikkaDiki|_office ki|_college ki|_party ki|akkaDiki|_meeting ki|mii inTiki|uuriki"),
    ("veLt", "veLL", "veLLindi", "veLLi", "veLLa", "veLLaali", "veLLu", "veLd", 11, "inTiki|_office ki|_college ki|_market ki|bayaTiki|uuriki|_movie ki|guDiki|_shopping ki|akkaDiki"),
    ("poot", "pooy", "pooyindi", "pooyi", "poo", "poovaali", "poo", "pood", 6, "inTiki|bayaTiki|uuriki|_movie ki"),
    ("unT", "unn", "undi", "uNDi", "uNDa", "uNDaali", "uNDu", "und", 6, "inTloo|ikkaDa|akkaDa|_free gaa|_busy gaa|_office loo"),
    ("cept", "cepp", "ceppindi", "ceppi", "ceppa", "ceppaali", "ceppu", "cepd", 9, "adi|idi|nijam|naaku|niiku|vaaDiki|ammaki|naannaki|oka viSayam|_story"),
    ("cuust", "cuuS", "cuusindi", "cuusi", "cuuDa", "cuuDaali", "cuuDu", "cuudd", 9, "_movie|_tv|_message|_photo|_video|adi|idi|_match|ninnu|nannu"),
    ("tinT", "tinn", "tinindi", "tini", "tina", "tinaali", "tinu", "tind", 8, "annam|biryaani|_lunch|_dinner|_tiffin|doosa|iDlii|emaina|bayaTa"),
    ("taagut", "taag", "taagindi", "taagi", "taaga", "taagaali", "taagu", "taagud", 5, "niiLLu|_tea|_coffee|paalu|_juice"),
    ("ist", "icc", "iccindi", "icci", "ivva", "ivvaali", "ivvu", "idd", 8, "Dabbulu|adi|idi|_reply|_party|_phone|naaku|niiku|_gift"),
    ("teesukunT", "teesukunn", "teesukundi", "teesukuni", "teesukoo", "teesukoovaali", "teesukoo", "teesukund", 7, "_rest|_leave|_ticket|adi|idi|Dabbulu|mandulu|_photo|_care"),
    ("teest", "teeS", "teesindi", "teesi", "tiyya", "tiyyaali", "tiyyi", "teedd", 4, "_photo|_video|_door|_tv"),
    ("test", "tecc", "teccindi", "tecci", "tee", "teevaali", "tee", "tedd", 5, "kuuragaayalu|paalu|_food|adi|_gift|niiLLu"),
    ("teesukost", "teesukocc", "teesukoccindi", "teesukocci", "teesukuraa", "teesukuraavaali", "teesukuraa", "teesukodd", 4, "paalu|kuuragaayalu|_food|_laptop|adi|vaaDini"),
    ("maaTlaaDut", "maaTlaaD", "maaTlaaDindi", "maaTlaaDi", "maaTlaaDa", "maaTlaaDaali", "maaTlaaDu", "maaTlaaDud", 8, "niitoo|naatoo|vaaDitoo|ammatoo|_phone loo|taravaata|_sir too"),
    ("anukunT", "anukunn", "anukundi", "anukuni", "anukoo", "anukoovaali", "anukoo", "anukund", 7, "alaa|adee|ilaa|kaadu ani|vastaavu ani|baagunTundi ani"),
    ("anT", "ann", "andi", "ani", "ana", "anaali", "anu", "and", 6, "eem|alaa|adee|emoo"),
    ("aDugut", "aDig", "aDigindi", "aDigi", "aDaga", "aDagaali", "aDugu", "aDugud", 5, "adi|naannani|ammani|vaaDini|_doubt|Dabbulu|_help"),
    ("kaluct", "kalis", "kalisindi", "kalisi", "kalava", "kalavaali", "kaluvu", "kaludd", 3, "ninnu|vaaDini|_friends ni"),
    ("kalust", "kaliS", "kalisindi", "kalisi", "kalava", "kalavaali", "kaluvu", "kaludd", 6, "ninnu|vaaDini|_friends ni|reepu|saayantram"),
    ("paDukunT", "paDukunn", "paDukundi", "paDukuni", "paDukoo", "paDukoovaali", "paDukoo", "paDukund", 5, "neenu|ippuDu|tondaragaa|_late gaa"),
    ("nidrapoot", "nidrapooy", "nidrapooyindi", "nidrapooyi", "nidrapoo", "nidrapoovaali", "nidrapoo", "nidrapood", 3, "ippuDu|tondaragaa"),
    ("leest", "leec", "leecindi", "leeci", "leeva", "leevaali", "lee", "leedd", 3, "poddunnee|_late gaa|tondaragaa|aarinTiki"),
    ("konT", "konn", "kondi", "koni", "kona", "konaali", "konu", "kond", 5, "_phone|baTTalu|_dress|_car|_bike|iLLu|_gift|kuuragaayalu"),
    ("ammut", "amm", "ammindi", "ammi", "amma", "ammaali", "ammu", "ammud", 1.5, "_bike|_car|iLLu|_phone"),
    ("raast", "raaS", "raasindi", "raasi", "raaya", "raayaali", "raayi", "raadd", 4, "_exam|_notes|_letter|telugu loo|_assignment"),
    ("caduvut", "cadiv", "cadivindi", "cadivi", "cadava", "cadavaali", "caduvu", "caduvud", 3, "_book|_news|_message"),
    ("caduvukunT", "caduvukunn", "caduvukundi", "caduvukuni", "caduvukoo", "caduvukoovaali", "caduvukoo", "caduvukund", 4, "_exam ki|baagaa|raatri"),
    ("pampist", "pampinc", "pampincindi", "pampinci", "pampinca", "pampincaali", "pampincu", "pampidd", 6, "_photo|Dabbulu|_location|_file|_message|_link|_mail"),
    ("pamput", "pamp", "pampindi", "pampi", "pampa", "pampaali", "pampu", "pampud", 4, "_photo|_link|_location|_message|_video"),
    ("peDt", "peTT", "peTTindi", "peTTi", "peTTa", "peTTaali", "peTTu", "peDd", 6, "_message|_status|_leave|_phone|_photo|_group loo|_charging"),
    ("veest", "veeS", "veesindi", "veesi", "veyya", "veyyaali", "veyyi", "veedd", 4, "Dabbulu|_vote|_light|_door|_account loo"),
    ("veesukunT", "veesukunn", "veesukundi", "veesukuni", "veesukoo", "veesukoovaali", "veesukoo", "veesukund", 3, "_tablet|_dress|mandulu|_shirt|_jacket"),
    ("vinT", "vinn", "vindi", "vini", "vina", "vinaali", "vinu", "vind", 4, "paaTalu|naa maaTa|adi|_music|_song"),
    ("aaDut", "aaD", "aaDindi", "aaDi", "aaDa", "aaDaali", "aaDu", "aaDud", 4, "_cricket|_game|_match|aaTa"),
    ("paaDut", "paaD", "paaDindi", "paaDi", "paaDa", "paaDaali", "paaDu", "paaDud", 2, "paaTa|_song"),
    ("navvut", "navv", "navvindi", "navvi", "navva", "navvaali", "navvu", "navvud", 2, "enduku|baagaa"),
    ("eeDust", "eeDc", "eeDcindi", "eeDci", "eeDava", "eeDavaali", "eeDuvu", "eeDudd", 2, "enduku|baagaa|paapa"),
    ("marcipoot", "marcipooy", "marcipooyindi", "marcipooyi", "marcipoo", "marcipoovaali", "marcipoo", "marcipood", 4, "adi|_phone|_purse|_password|nannu"),
    ("aipoot", "aipooy", "aipooyindi", "aipooyi", "aipoo", "aipoovaali", "aipoo", "aipood", 3, "pani|_late|_battery|_exam"),
    ("avut", "ayy", "ayindi", "ayyi", "avva", "avvaali", "avvu", "avud", 6, "_late|_ready|_free|_busy|_pass|_start|_miss|artham"),
    ("veLLipoot", "veLLipooy", "veLLipooyindi", "veLLipooyi", "veLLipoo", "veLLipoovaali", "veLLipoo", "veLLipood", 3, "inTiki|tondaragaa|akkaDi nunci"),
    ("vacceest", "vacceeS", "vacceesindi", "vacceesi", "vacceyya", "vacceyyaali", "vacceyyi", "vacceedd", 2, "inTiki|tondaragaa|ippuDee"),
    ("ceerukunT", "ceerukunn", "ceerukundi", "ceerukuni", "ceerukoo", "ceerukoovaali", "ceerukoo", "ceerukund", 2, "inTiki|_office ki|akkaDiki"),
    ("bayaldeerut", "bayaldeer", "bayaldeerindi", "bayaldeeri", "bayaldeera", "bayaldeeraali", "bayaldeeru", "bayaldeerud", 3, "inTi nunci|_office nunci|ippuDee|poddunnee"),
    ("aagut", "aag", "aagindi", "aagi", "aaga", "aagaali", "aagu", "aagud", 3, "konceem|ikkaDa|akkaDa|vaana"),
    ("aalocist", "aalocinc", "aalocincindi", "aalocinci", "aalocinca", "aalocincaali", "aalocincu", "aalocidd", 3, "eem|enduku|daani gurinci|baagaa"),
    ("teliyajeest", "teliyajeeS", "teliyajeesindi", "teliyajeesi", "teliyajeyya", "teliyajeyyaali", "teliyajeyyi", "teliyajeedd", 1, "viSayam"),
    ("telusukunT", "telusukunn", "telusukundi", "telusukuni", "telusukoo", "telusukoovaali", "telusukoo", "telusukund", 2, "viSayam|nijam|taravaata"),
    ("neercukunT", "neercukunn", "neercukundi", "neercukuni", "neercukoo", "neercukoovaali", "neercukoo", "neercukund", 2, "telugu|_driving|_dance|vanTa|_english"),
    ("kuurcunT", "kuurcunn", "kuurcundi", "kuurcuni", "kuurcoo", "kuurcoovaali", "kuurcoo", "kuurcund", 2, "ikkaDa|akkaDa|pakkana"),
    ("nilabaDt", "nilabaDD", "nilabaDindi", "nilabaDi", "nilabaDa", "nilabaDaali", "nilabaDu", "nilabaDd", 1, "akkaDa|_line loo"),
    ("paDt", "paDD", "paDindi", "paDi", "paDa", "paDaali", "paDu", "paDd", 3, "kinda|vaana|bhaya|kaSTa"),
    ("bhayapaDt", "bhayapaDD", "bhayapaDindi", "bhayapaDi", "bhayapaDa", "bhayapaDaali", "bhayapaDu", "bhayapaDd", 2, "enduku|baagaa"),
    ("baadhapaDt", "baadhapaDD", "baadhapaDindi", "baadhapaDi", "baadhapaDa", "baadhapaDaali", "baadhapaDu", "baadhapaDd", 2, "enduku|caalaa"),
    ("kaSTapaDt", "kaSTapaDD", "kaSTapaDindi", "kaSTapaDi", "kaSTapaDa", "kaSTapaDaali", "kaSTapaDu", "kaSTapaDd", 2, "caalaa|baagaa"),
    ("iSTapaDt", "iSTapaDD", "iSTapaDindi", "iSTapaDi", "iSTapaDa", "iSTapaDaali", "iSTapaDu", "iSTapaDd", 1, "caalaa"),
    ("nammut", "namm", "nammindi", "nammi", "namma", "nammaali", "nammu", "nammud", 2, "ninnu|nannu|vaaDini"),
    ("gelust", "geliS", "gelicindi", "gelici", "gelava", "gelavaali", "geluvu", "geludd", 2, "_match|manam"),
    ("ooDipoot", "ooDipooy", "ooDipooyindi", "ooDipooyi", "ooDipoo", "ooDipoovaali", "ooDipoo", "ooDipood", 1, "_match"),
    ("dorukut", "dorik", "dorikindi", "doriki", "doraka", "dorakaali", "doruku", "dorukud", 2, "_ticket|_leave|_job"),
    ("kudurut", "kudir", "kudirindi", "kudiri", "kudara", "kudaraali", "kuduru", "kudurud", 2, "naaku|niiku|reepu"),
    ("jarugut", "jarig", "jarigindi", "jarigi", "jaraga", "jaragaali", "jarugu", "jarugud", 3, "eem|adi|peLLi|_meeting"),
    ("modaleDt", "modaleTT", "modaleTTindi", "modaleTTi", "modaleTTa", "modaleTTaali", "modaleTTu", "modaleDd", 1, "pani|_work"),
    ("kaDt", "kaTT", "kaTTindi", "kaTTi", "kaTTa", "kaTTaali", "kaTTu", "kaDd", 2, "_bill|_rent|_fees|iLLu"),
    ("kaDugut", "kaDig", "kaDigindi", "kaDigi", "kaDaga", "kaDagaali", "kaDugu", "kaDugud", 1, "ceetulu|_car|ginnelu"),
    ("utukut", "utik", "utikindi", "utiki", "utaka", "utakaali", "utuku", "utukud", 1, "baTTalu"),
    ("tuDust", "tuDic", "tuDicindi", "tuDici", "tuDava", "tuDavaali", "tuDuvu", "tuDudd", 1, "iLLu"),
    ("vanDut", "vanD", "vanDindi", "vanDi", "vanDa", "vanDaali", "vanDu", "vanDud", 2, "annam|kuura|biryaani|_chicken"),
    ("vetukut", "vetik", "vetikindi", "vetiki", "vetaka", "vetakaali", "vetuku", "vetukud", 2, "_phone|_job|iLLu|_keys"),
    ("kanukkunT", "kanukkunn", "kanukkundi", "kanukkuni", "kanukkoo", "kanukkoovaali", "kanukkoo", "kanukkund", 1.5, "adi|_address"),
    ("cuusukunT", "cuusukunn", "cuusukundi", "cuusukuni", "cuusukoo", "cuusukoovaali", "cuusukoo", "cuusukund", 2, "jaagrattagaa|pillalni|adi"),
    ("ceesukunT", "ceesukunn", "ceesukundi", "ceesukuni", "ceesukoo", "ceesukoovaali", "ceesukoo", "ceesukund", 4, "peLLi|_plan|artham|_download|_book"),
    ("ceppukunT", "ceppukunn", "ceppukundi", "ceppukuni", "ceppukoo", "ceppukoovaali", "ceppukoo", "ceppukund", 1, "kaburlu"),
    ("vaaDut", "vaaD", "vaaDindi", "vaaDi", "vaaDa", "vaaDaali", "vaaDu", "vaaDud", 2, "_phone|_app|idi"),
    ("dint", "dimp", "dimpindi", "dimpi", "dimpa", "dimpaali", "dimpu", "dimpud", 0.5, "ikkaDa"),
    ("digut", "dig", "digindi", "digi", "diga", "digaali", "digu", "digud", 2, "_bus|_train|_photo|kindaki"),
    ("ekkut", "ekk", "ekkindi", "ekki", "ekka", "ekkaali", "ekku", "ekkud", 2, "_bus|_train|_auto"),
    ("naDust", "naDic", "naDicindi", "naDici", "naDava", "naDavaali", "naDuvu", "naDudd", 1.5, "roojuu|baagaa"),
    ("naDuput", "naDip", "naDipindi", "naDipi", "naDapa", "naDapaali", "naDupu", "naDupud", 1.5, "_bike|_car"),
    ("tirugut", "tirig", "tirigindi", "tirigi", "tiraga", "tiragaali", "tirugu", "tirugud", 2, "bayaTa|_city|eppuDuu"),
    ("vadilest", "vadileeS", "vadileesindi", "vadileesi", "vadileyya", "vadileyyaali", "vadileyyi", "vadileedd", 2, "adi|nannu|ikkaDa"),
    ("maarut", "maar", "maarindi", "maari", "maara", "maaraali", "maaru", "maarud", 1.5, "caalaa|_plan"),
    ("maarust", "maarc", "maarcindi", "maarci", "maarca", "maarcaali", "maarcu", "maarcudd", 1, "_plan|_password|_dress"),
    ("aapeest", "aapeeS", "aapeesindi", "aapeesi", "aapeyya", "aapeyyaali", "aapeyyi", "aapeedd", 1.5, "adi|_work"),
    ("vaccinT", "nacc", "naccindi", "nacci", "nacca", "naccaali", "nacca", "naccud", 0.5, "adi|naaku"),
    ("naccut", "nacc", "naccindi", "nacci", "nacca", "naccaali", "nacca", "naccud", 3, "naaku|niiku|_movie|adi"),
    ("pilust", "pilic", "pilicindi", "pilici", "pilava", "pilavaali", "piluvu", "piludd", 2.5, "amma|nannu|ninnu|_party ki"),
    ("cacchipoot", "cacchipooy", "cacchipooyindi", "cacchipooyi", "cacchipoo", "cacchipoovaali", "cacchipoo", "cacchipood", 0.3, "navvi"),
    ("alasipoot", "alisipooy", "alisipooyindi", "alisipooyi", "alisipoo", "alisipoovaali", "alisipoo", "alisipood", 1, "baagaa|pani ceesi"),
    ("kottut", "koTT", "koTTindi", "koTTi", "koTTa", "koTTaali", "koTTu", "koDd", 1.5, "vaaDini|nannu|_bore"),
    ("koDt", "koTT", "koTTindi", "koTTi", "koTTa", "koTTaali", "koTTu", "koDd", 2, "_bore|_six|vaaDini"),
    ("tiDt", "tiTT", "tiTTindi", "tiTTi", "tiTTa", "tiTTaali", "tiTTu", "tiDd", 1.5, "nannu|amma|_boss"),
    ("maanest", "maaneeS", "maaneesindi", "maaneesi", "maaneyya", "maaneyyaali", "maaneyyi", "maaneedd", 1, "adi|_smoking"),
    ("vaDDist", "vaDDinc", "vaDDincindi", "vaDDinci", "vaDDinca", "vaDDincaali", "vaDDincu", "vaDDidd", 0.5, "annam"),
    ("sahaayam ceest", "sahaayam ceeS", "sahaayam ceesindi", "sahaayam ceesi", "sahaayam ceyya", "sahaayam ceyyaali", "sahaayam ceyyi", "sahaayam cedd", 0.7, "naaku"),
    ("prayatnist", "prayatninc", "prayatnincindi", "prayatninci", "prayatninca", "prayatnincaali", "prayatnincu", "prayatnidd", 0.7, "malli|baagaa"),
    ("navvist", "navvinc", "navvincindi", "navvinci", "navvinca", "navvincaali", "navvincu", "navvidd", 0.4, "nannu"),
    ("ceeyist", "ceeyinc", "ceeyincindi", "ceeyinci", "ceeyinca", "ceeyincaali", "ceeyincu", "ceeyidd", 0.8, "_recharge|_repair|pani"),
    ("cuupist", "cuupinc", "cuupincindi", "cuupinci", "cuupinca", "cuupincaali", "cuupincu", "cuupidd", 1.5, "naaku|_photo|_phone"),
    ("vinipist", "vinipinc", "vinipincindi", "vinipinci", "vinipinca", "vinipincaali", "vinipincu", "vinipidd", 1, "naaku|baagaa"),
    ("kanipist", "kanipinc", "kanipincindi", "kanipinci", "kanipinca", "kanipincaali", "kanipincu", "kanipidd", 1.5, "naaku|akkaDa"),
    ("anipist", "anipinc", "anipincindi", "anipinci", "anipinca", "anipincaali", "anipincu", "anipidd", 1.5, "naaku|alaa"),
    ("gurtupeTTukunT", "gurtupeTTukunn", "gurtupeTTukundi", "gurtupeTTukuni", "gurtupeTTukoo", "gurtupeTTukoovaali", "gurtupeTTukoo", "gurtupeTTukund", 0.7, "adi"),
    ("peTTukunT", "peTTukunn", "peTTukundi", "peTTukuni", "peTTukoo", "peTTukoovaali", "peTTukoo", "peTTukund", 1.5, "_status|_dp|daggara|gurtu"),
    ("uncut", "unc", "uncindi", "unci", "unca", "uncaali", "uncu", "uncud", 1, "daggara|akkaDa"),
    ("daacut", "daac", "daacindi", "daaci", "daaca", "daacaali", "daacu", "daacud", 0.6, "Dabbulu|nijam"),
    ("moosapoot", "moosapooy", "moosapooyindi", "moosapooyi", "moosapoo", "moosapoovaali", "moosapoo", "moosapood", 0.4, "baagaa"),
    ("penchut", "penc", "pencindi", "penci", "penca", "pencaali", "pencu", "pencud", 0.6, "_volume|_salary"),
    ("taggist", "tagginc", "taggincindi", "tagginci", "tagginca", "taggincaali", "taggincu", "taggidd", 0.8, "_volume|_weight"),
    ("taggut", "tagg", "taggindi", "taggi", "tagga", "taggaali", "taggu", "taggud", 1, "jvaram|_weight|noppi"),
    ("perugut", "perig", "perigindi", "perigi", "peraga", "peragaali", "perugu", "perugud", 1, "_weight|_price"),
    ("vaduluk unT", "vadulukunn", "vadulukundi", "vadulukuni", "vadulukoo", "vadulukoovaali", "vadulukoo", "vadulukund", 0.3, "adi"),
    ("saripoot", "saripooy", "saripooyindi", "saripooyi", "saripoo", "saripoovaali", "saripoo", "saripood", 1, "adi|Dabbulu"),
    ("paaDaipoot", "paaDaipooy", "paaDaipooyindi", "paaDaipooyi", "paaDaipoo", "paaDaipoovaali", "paaDaipoo", "paaDaipood", 0.8, "_phone|_laptop|_bike"),
]
VERBS = [v for v in VERBS if " " not in v[0] and v[0] != "vaccinT"]



def _derived_verbs():
    """The same verbs as they are said: contracted (cuuskoo for cuusukoo, veLtunnaa / eLtunnaa) and compound (ceeseyyi,
    veLLipoo): the two commonest helpers after any conjunctive."""
    out = []
    for v in VERBS:
        stems, w, objects = v[:8], v[8], v[9]
        for a, b in (("eesuk", "eesk"), ("uusuk", "uusk"), ("elusuk", "elusk"), ("aDuk", "aDk"), ("eercuk", "eercuk"),
                     ("iisuk", "iisk"), ("caduvuk", "caduvk")):
            if a in stems[0] and a != b:
                out.append((*(x.replace(a, b) for x in stems), w * 0.45, objects))
        if stems[0].startswith("veL"):
            out.append((*(x[1:] for x in stems), w * 0.12, objects))
        conj = stems[3]
        if conj.endswith("i") and not conj.endswith(("eesi", "ooyi", "uni")) and conj not in ("ayyi", "uNDi", "ani"):
            b = conj[:-1]
            out.append((b + "eest", b + "eeS", b + "eesindi", b + "eesi", b + "eyya", b + "eyyaali", b + "eyyi", b + "eedd", w * 0.10, objects))
            out.append((conj + "poot", conj + "pooy", conj + "pooyindi", conj + "pooyi", conj + "poo", conj + "poovaali",
                        conj + "poo", conj + "pood", w * 0.03, objects))
        elif conj.endswith("eesi") and len(conj) <= 6:
            b = conj[:-1]
            out.append((b + "eest", b + "eeS", b + "eesindi", b + "eesi", b + "eyya", b + "eyyaali", b + "eyyi", b + "eedd", w * 0.08, objects))
    return out


VERBS += _derived_verbs()

DUR_ENDS = [("unnaa(nu)", 14, "neenu"), ("unnaav(u)", 11, "nuvvu"), ("unnaaDu", 6, "vaaDu"), ("undi", 6, "aame"),
            ("unnaaru", 7, "miiru"), ("unnaam(u)", 4, "manam"), ("unnaayi", 2, ""), ("unnaavaa", 3, "nuvvu"),
            ("unnaaraa", 3, "miiru"), ("unnaaDaa", 1, "vaaDu"), ("undaa", 1, "aame"), ("unnaa", 3, "neenu"),
            ("uu", 0.8, ""), ("unnappuDu", 0.8, "neenu"), ("unTee", 0.5, "vaaDu"), ("unTaaru", 0.4, "vaaLLu"),
            ("unnaanu ani", 0.2, "neenu"), ("unnaarani", 0.1, ""), ("unna", 0.5, ""),
            ("unnaavoo", 0.2, "nuvvu"), ("unnaaroo", 0.2, "miiru"), ("undoo", 0.2, ""), ("unnaDu", 0.5, "vaaDu"),
            ("unDru", 0.35, "vaaLLu"), ("unnaru", 0.3, "vaaLLu"), ("unnadi", 0.25, "aame"), ("unnaTTu", 0.2, ""),
            ("uunee", 0.25, ""), ("uu undi", 0.2, "aame"), ("unnanduku", 0.15, "nuvvu"), ("unnaave", 0.2, "nuvvu")]
FUT_ENDS = [("aa(nu)", 14, "neenu"), ("aav(u)", 7, "nuvvu"), ("aaDu", 5, "vaaDu"), ("undi", 4, "aame"),
            ("aaru", 6, "miiru"), ("aam(u)", 4, "manam"), ("aayi", 1.5, ""), ("aavaa", 5, "nuvvu"),
            ("aaraa", 3.5, "miiru"), ("aaDaa", 1, "vaaDu"), ("undaa", 1, "aame"), ("ee", 5, "nuvvu"),
            ("aanani", 1, "neenu"), ("aaDani", 0.4, "vaaDu"), ("aarani", 0.3, "vaaLLu"), ("aamaa", 0.6, "manam"),
            ("aaDeemoo", 0.3, "vaaDu"), ("aaremoo", 0.3, "vaaLLu"), ("undani", 0.3, ""), ("aanu raa", 0.6, "neenu"),
            ("aalee", 0.4, "neenu"), ("adi", 0.6, "aame"), ("aDu", 0.6, "vaaDu"), ("aru", 0.5, "vaaLLu"), ("aavoo", 0.15, "nuvvu"),
            ("undoo", 0.2, ""), ("aaroo", 0.15, "vaaLLu"), ("aaree", 0.1, "vaaLLu"), ("aav(u) kadaa", 0.4, "nuvvu"), ("aanulee", 0.3, "neenu")]
PAST_ENDS = [("aa(nu)", 14, "neenu"), ("aav(u)", 8, "nuvvu"), ("aaDu", 7, "vaaDu"), ("aaru", 7, "miiru"),
             ("aam(u)", 5, "manam"), ("aayi", 1.5, ""), ("aavaa", 6, "nuvvu"), ("aaraa", 4, "miiru"),
             ("aaDaa", 1.2, "vaaDu"), ("aaka", 2.5, "neenu"), ("aanani", 0.6, "neenu"), ("aaDani", 0.3, "vaaDu"),
             ("aarani", 0.3, "vaaLLu"), ("aamaa", 0.3, "manam"), ("aamani", 0.2, "manam"),
             ("aavoo", 0.25, "nuvvu"), ("aaDoo", 0.2, "vaaDu"), ("aaroo", 0.25, "miiru"), ("aane", 0.1, "neenu"),
             ("aavee", 0.15, "nuvvu"), ("aanugaa", 0.15, "neenu"), ("aakee", 0.2, "neenu"), ("aav(u) kadaa", 0.4, "nuvvu")]
# Telangana past: vaccina, vaccinav, vaccinDu, vaccinru.
CONJ_ENDS = [("", 6, "neenu"), ("na", 1.8, "neenu"), ("nav(u)", 1.0, "nuvvu"), ("nDu", 0.5, "vaaDu"),
             ("nru", 0.4, "vaaLLu"), ("nDru", 0.5, "vaaLLu"), ("nna", 0.2, "neenu"), ("nadaa", 0.2, ""), ("ndee", 0.2, ""), ("naTlu", 0.2, ""),
             ("nanDuku", 0.1, ""), ("nanduku", 0.3, "miiru"), ("naa kuuDaa", 0.2, "nuvvu"), ("nam", 0.3, "manam"), ("nappuDu", 1.2, "neenu"), ("nanduku", 0.6, "nuvvu"),
             ("naa", 1.2, "nuvvu"), ("na taravaata", 0.5, "neenu"), ("napuDu", 0.3, ""), ("nadi", 0.4, ""),
             ("navaaDu", 0.1, ""), ("naTTu", 0.3, ""), ("nanta", 0.2, "")]
NEG_ENDS = [("ku", 6, "nuvvu"), ("kanDi", 2.5, "miiru"), ("kunDaa", 2.5, "nuvvu"), ("leedu", 9, "neenu"),
            ("leedaa", 2.5, "nuvvu"), ("leenu", 2.5, "neenu"), ("leevu", 0.7, "nuvvu"), ("leeru", 0.7, "vaaLLu"),
            ("nu", 4, "neenu"), ("v(u)", 1.3, "nuvvu"), ("Du", 1.4, "vaaDu"), ("du", 1.6, "aame"), ("ru", 1.4, "vaaLLu"),
            ("m(u)", 0.6, "manam"), ("vaa", 1.6, "nuvvu"), ("raa", 0.6, "miiru"), ("DaaniKi", 1.4, ""), ("Dam", 1.6, ""),
            ("TaaniKi", 0.8, ""), ("TleedU", 2.6, "neenu"), ("Tleedaa", 0.8, "nuvvu"), ("galanu", 0.7, "neenu"),
            ("galav(u)", 0.5, "nuvvu"), ("galavaa", 0.8, "nuvvu"), ("galaraa", 0.8, "miiru"), ("nivvu", 0.8, ""),
            ("nivvaDu", 0.2, ""), ("mani", 0.9, "nannu"), ("mannaaDu", 0.4, "vaaDu"), ("mannaaru", 0.4, "vaaLLu"),
            ("kapootee", 0.9, "nuvvu"), ("kapooyinaa", 0.2, "nuvvu"), ("leekapooyaa(nu)", 0.8, "neenu"),
            ("leekapootunnaa(nu)", 0.6, "neenu"), ("bootunnaa(nu)", 0.3, "neenu"), ("lanukunTunnaa(nu)", 0.0, ""),
            ("ka", 0.5, ""), ("kunTee", 0.3, "nuvvu"), ("neeleedu", 0.3, "neenu"), ("lee", 1.6, "neenu"), ("leedugaa", 0.3, "nuvvu"), ("leedoo", 0.2, ""),
            ("neevaddu", 0.15, ""), ("kee", 0.3, "nuvvu"), ("kuraa", 0.4, "nuvvu"), ("kuuDadu", 0.4, ""), ("Taleedu", 1.0, "neenu"),
            ("Tle", 0.5, "neenu"), ("vee", 0.3, "nuvvu"), ("mandi", 0.4, "aame"), ("ccu", 0.0, "")]
NEG_ENDS = [(e.replace("Ki", "ki").replace("U", "u"), w, s) for e, w, s in NEG_ENDS if w > 0]
OBL_ENDS = [("", 6, "neenu"), ("ani", 1.6, "naaku"), ("ani undi", 1.4, "naaku"), ("naa", 0.9, "neenu"),
            ("anukunTunnaa(nu)", 0.8, "neenu"), ("ani anukunTunnaa(nu)", 0.8, "neenu"), ("anTee", 1, "nuvvu"),
            ("si vaccindi", 0.5, "neenu"), ("si undi", 0.4, "")]


def verb_forms(v):
    """(canonical form, weight, subject) of every generated form of a verb."""
    dur, past, p3, conj, neg, obl, imp, hort, w, _ = v
    out = []
    for e, x, s in DUR_ENDS:
        out.append((dur + e, w * x * 1.0, s))
    for e, x, s in FUT_ENDS:
        out.append((dur + e, w * x * 1.0, s))
    for e, x, s in PAST_ENDS:
        out.append((past + e, w * x * 1.0, s))
    out.append((p3, w * 7, "aame"))
    out.append((p3[:-1] + "aa", w * 3, ""))
    for e, x, s in CONJ_ENDS:
        if conj.endswith("kuni") and e.startswith("n"):  # ceesukunna, not ceesukunina
            e = "na" + e[2:] if e.startswith("na") else e
            out.append((conj[:-1] + e, w * x, s))
        else:
            out.append((conj + e, w * x, s))
    for e, x, s in NEG_ENDS:
        out.append((neg + e, w * x, s))
    for e, x, s in OBL_ENDS:
        base = obl[:-1] if e.startswith(("ani", "anu", "anT")) and obl.endswith("i") else obl
        if e == "naa":
            out.append((obl[:-1] + "aa", w * x, s))
        elif e.startswith("si"):
            out.append((obl[:-1] + e, w * x, s))
        else:
            out.append((base + e, w * x, s))
    out.append(((neg[:-1] if neg.endswith("a") and not neg.endswith("aa") else neg + "v") + "accu", w * 1.2, "nuvvu"))
    out.append(((neg[:-1] if neg.endswith("a") and not neg.endswith("aa") else neg + "v") + "occu", w * 1.6, "nuvvu"))
    out.append(((neg[:-1] if neg.endswith("a") and not neg.endswith("aa") else neg + "v") + "accaa", w * 0.7, "neenu"))
    out.append((imp, w * (1 if imp == "tee" else 9), "nuvvu"))  # "te" is also the commonest slip of "the"
    polite = {"raa": "ranDi", "poo": "ponDi", "tee": "tenDi"}.get(imp) or (neg if neg.endswith("a") else imp) + "nDi"
    out.append((polite, w * 5, "miiru"))
    out.append((hort + "aam(u)", w * 5, "manam"))
    out.append((hort + "aamaa", w * 2.2, "manam"))
    return [(re.sub(r"\s+", " ", f), x, s) for f, x, s in out]


SUBJECT_ALTS = {
    "neenu": ["neenu"] * 6 + ["neenu kuuDaa", "neenee"],
    "nuvvu": ["nuvvu"] * 7 + ["nuvvu kuuDaa", "nuvvee"],
    "vaaDu": ["vaaDu", "vaaDu", "atanu", "anna", "tammuDu", "baabu", "aayana", "_friend", "ravi"],
    "aame": ["aame", "amma", "akka", "celli", "tanu", "adi", "vadina", "paapa"],
    "miiru": ["miiru", "miiru", "miiru", "naanna", "_sir", "andaruu"],
    "vaaLLu": ["vaaLLu", "vaaLLu", "andaruu", "pillalu", "_friends"],
    "manam": ["manam", "manam", "meemu", "iddaram", "andaram"],
    "naaku": ["naaku"], "nannu": ["nannu"], "": [""],
}
TIMES = ("reepu ippuDu iirooju saayantram raatri poddunna ninna taravaata tondaragaa ippuDee roojuu ellunDi madhyaahnam "
         "vacce_vaaram malli mundu _weekend _tomorrow _today").replace("vacce_vaaram", "vacceevaaram").split()
QUESTIONS = "enduku eppuDu elaa ekkaDa evaru".split()
TAILS = ["raa"] * 5 + ["anDi"] * 3 + ["_bro", "_bro", "anna", "akka", "kadaa", "kadaa", "maamaa", "_sir", "ani", "ceppu"]

NOUNS = """inTi iLLu uuru uuri pani annam niiLLu paalu Dabbulu _phone roojulu roojuloo samayam peLLi panDaga paaTa paaTalu
aaTa maaTa maaTalu viSayam viSayaalu manci ceDu kotta paata peddaa pedda cinna ekkuva takkuva kaDupu tala kaalu kaaLLu ceyyi
ceetulu kaLLu manasu praaNam jiivitam preema sneeham sneehitulu sneehituDu kopam baadha santoosham aanandam bhayam siggu
nammakam aaSa kala kalalu nijam abaddham tappu samasya samaadhaanam praSna kaaraNam avasaram avakaaSam sahaayam aarogyam
jvaram noppi daggu jalubu mandu mandulu vaidyuDu aasupatri baDi pillalu pilla abbaayi ammaayi abbaayilu ammaayilu manuSulu
maniSi janam kuTumbam amma naanna anna akka tammuDu celli cellelu vadina baava maamayya attayya taatayya naanamma ammamma
baabaai pinni kooDalu alluDu bhaarya bharta koDuku kuuturu manavaDu kuura kuuragaayalu pappu saambaar rasam perugu majjiga
nuune uppu kaaram tiipi pulupu koobbari maamiDi araTi panDu panDlu puulu ceTTu vaana enDa cali gaali cinema varSam nela
vaaram samvatsaram roju gaNTa gaNTalu nimiSam nimiSaalu udayam saayantram raatri madhyaahnam ninna reepu ellunDi monna
somavaaram mangaLavaaram budhavaaram guruvaaram Sukravaaram Sanivaaram aadivaaram baTTalu ciira cokkaa ceppulu bangaaram
guDi deevuDu puuja prasaadam telugu bhaaSa kathaa katha pustakam pustakaalu uttaram kaburu kaburlu vaarta vaartalu paTnam
nagaram raastaa daari vaipu pakkana mundara venaka paina kinda lopala bayaTa madhyaloo daggara duuram kuDi eDama
okaTi renDu muuDu naalugu aidu aaru eeDu enimidi tommidi padi iravai muppai nalabhai yaabhai vanda veyyi lakSa sagam konni
anni enni koncem caalaa mottam migataa anta inta enta ilaa alaa elaa ikkaDa akkaDa ekkaDa ippuDu appuDu eppuDu evaruu evaroo
eedoo eemoo eppuDoo ekkaDoo enduku endukanTee anduku anduke kaabaTTi ayitee aitee ayinaa ainaa kaani leekapootee leedaa
mariyu leekunTee kuuDaa maatramee kuuDaa kevalam asalu nijamgaa baagaa tvaragaa melligaa gaTTigaa neemmadigaa hathaattugaa
tappakunDaa baSaa bahuSaa bahusaa kaccitamgaa andangaa haayigaa cakkagaa cakkani andamaina andam manciga manciDi gurinci
kosam koosam valla nunci varaku daakaa lopu taravaata mundu tarvaata lagaa laagaa laanTi vanTi miida loo ki ku ni nu too gaa
naa nii mii maa mana vaaDi aame aayana vaaLLa tana naadi niidi miidi maadi manadi vaaDidi evaridi naaku niiku miiku maaku
manaku vaaDiki aameki aayanaki vaaLLaki tanaki nannu ninnu mimmalni mammalni manalni vaaDini aameni aayanani vaaLLani tanani
naatoo niitoo miitoo maatoo manatoo vaaDitoo aametoo vaaLLatoo neenu nuvvu miiru meemu manam vaaDu aame aayana vaaLLu tanu
idi adi ivi avi eedi eevi evaru evariki evarini evaritoo evarikoosam daaniki diiniki daanni diinni daantoo diintoo deeniki
undi unnaayi leedu leevu kaadu kaavaali vaddu caalu vaccu raadu telusu teliidu istam iSTam kaSTam suluvu sulabham kudaradu
kudurutundi baagundi baagaaleedu baagunnaayi baagunnaaru baagunTundi avutundi avvadu kaaleedu ayindi ayipooyindi nacciindi
naccaleedu aakali daaham nidra oopika visugu cirraaku gola saradaa sarada saradaagaa alavaaTu paddhati niyamam nirNayam
udyoogam jiitam kharcu appu dhara cavaka kharidu ammakam bharuvu teelika podugu poTTi laavu sannam andagaaDu andagatte
telivi telivaina picci buddhi moham pedavulu gunDe juTTu buggalu paLLu ceviulu cevulu mukku nooru meDa bhujam viipu
vanTillu vanTagadi gadi gadiloo talupu kiTikii mancam kurcii balla diipam giNNe gariTe kancam paLLem gaajulu ungaram
jaagratta jaagrattagaa oorpu gauravam viluva maryaada kSamaapaNa dhanyavaadaalu namaskaaram svaagatam subhaakaankSalu
subharaatri subhoodayam abhinandanalu aaSiirvaadam aaSiissulu""".split()
CASES = [("", 10), ("ki", 2.5), ("ni", 1.5), ("loo", 2), ("too", 1.2), ("koosam", 0.5), ("nunci", 0.4), ("gurinci", 0.3),
         ("ee", 0.5), ("aa", 0.4), ("kuuDaa", 0.1)]


def generated_sentences(rng, n):
    """`n` canonical chat sentences built from the verb table: subject, time, object, verb form in agreement."""
    forms = [(f, x, s, v) for v in VERBS for f, x, s in verb_forms(v)]
    cum = list(itertools.accumulate(x for _, x, _, _ in forms))
    out = []
    for _ in range(n):
        f, _, s, v = rng.choices(forms, cum_weights=cum)[0]
        parts = []
        if rng.random() < 0.38 and s:
            parts.append(rng.choice(SUBJECT_ALTS[s]))
        if rng.random() < 0.30:
            parts.append(rng.choice(TIMES))
        if rng.random() < 0.55:
            parts.append(rng.choice(v[9].split("|")))
        if rng.random() < 0.10:
            parts.append(rng.choice(QUESTIONS))
        parts.append(f)
        if rng.random() < 0.24:
            parts.append(rng.choice(TAILS))
        out.append(" ".join(parts))
    return out


def read_words(path):
    """(nouns, words) of te.words.txt."""
    nouns, words = [], []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            kind, _, rest = line.strip().partition(": ")
            if kind == "noun":
                nouns += rest.split()
            elif kind == "word":
                words += rest.split()
    return nouns, words


def noun_words(rng, n, nouns, words):
    """`n` short canonical phrases around the noun and function-word list with its case endings."""
    cum = list(itertools.accumulate(x for _, x in CASES))
    out = []
    ends = ["undi", "leedu", "kaavaali", "baagundi", "eedi", "ekkaDa", "vaddu", "ceppu", "unnaayi", "gurinci", "kaadu", "enta"]
    first_function = NOUNS.index("okaTi")
    nouns = NOUNS[:first_function] * 2 + nouns
    words = NOUNS[first_function:] * 2 + words
    for _ in range(n):
        noun = rng.random() < 0.55
        w = rng.choice(nouns if noun else words)
        c = rng.choices(CASES, cum_weights=cum)[0][0] if noun else ""
        if c in ("koosam", "nunci", "gurinci", "kuuDaa") or (c in ("ki", "loo", "too") and rng.random() < 0.25):
            w = w + " " + c
        elif c in ("ee", "aa"):
            w = (w[:-1] if w[-1] in "aiueo" and w[-2:-1] not in "aiueo" else w) + c
        elif c in ("ki", "ni", "loo", "too") and w.endswith("am"):
            w = w[:-2] + {"ki": "aaniki", "ni": "aanni", "loo": "amloo", "too": "amtoo"}[c]
        else:
            w += c
        out.append(w if rng.random() < 0.4 else w + " " + rng.choice(ends))
    return out


# ---- Telugu script -> canonical notation ----------------------------------------------------------------------------

_CONS = dict(zip("కఖగఘఙచఛజఝఞటఠడఢణతథదధనపఫబభమయరఱలళవశషసహ",
                 "k kh g gh n c ch j jh n T Th D Dh N t th d dh n p ph b bh m y r r l L v S S s h".split()))
_VOW = {"అ": "a", "ఆ": "aa", "ఇ": "i", "ఈ": "ii", "ఉ": "u", "ఊ": "uu", "ఋ": "ru", "ఎ": "e", "ఏ": "ee", "ఐ": "ai", "ఒ": "o",
        "ఓ": "oo", "ఔ": "au"}
_SIGN = {"ా": "aa", "ి": "i", "ీ": "ii", "ు": "u", "ూ": "uu", "ృ": "ru", "ె": "e", "ే": "ee", "ై": "ai", "ొ": "o", "ో": "oo", "ౌ": "au"}
TELUGU_RE = re.compile(r"[\u0c00-\u0c7f]")


def from_script(word):
    """A Telugu-script word in the canonical notation ("చేస్తున్నావు" -> "ceestunnaavu"), or None."""
    out = []
    pending = False  # a consonant waiting for its vowel
    for i, ch in enumerate(word):
        if ch in "\u200c\u200d":
            continue
        if ch in _CONS:
            if pending:
                out.append("a")
            out.append(_CONS[ch])
            pending = True
        elif ch in _SIGN:
            if not pending:
                return None
            out.append(_SIGN[ch])
            pending = False
        elif ch == "్":
            pending = False
        elif ch in _VOW:
            if pending:
                out.append("a")
            out.append(_VOW[ch])
            pending = False
        elif ch in "ంఁ":
            if pending:
                out.append("a")
                pending = False
            nxt = word[i + 1] if i + 1 < len(word) else ""
            out.append("m" if nxt in "పఫబభమ" or nxt == "" or nxt not in _CONS else "n")
        elif ch == "ః":
            if pending:
                out.append("a")
                pending = False
            out.append("H")
        else:
            return None
    if pending:
        out.append("a")
    s = "".join(out)
    # The spoken finals people drop: -aanu, -aavu, -aamu of verbs.
    s = re.sub(r"(aa)(nu)$", r"\1(\2)", s)
    s = re.sub(r"(aa[vm])(u)$", r"\1(\2)", s)
    return s


def canonical_from_script(text):
    """A mixed Telugu-script / Latin line in the canonical notation; words that can't be read become breaks ("")."""
    out = []
    for t in re.findall(r"[\u0c00-\u0c7f\u200c\u200d]+|[A-Za-z']+|[^\s]", text):
        if TELUGU_RE.match(t):
            c = from_script(t)
            out.append(c if c else ",")
        elif t[0].isalpha():
            out.append("_" + t.lower())
        else:
            out.append(t)
    return out


def render_mixed(renderer, items, st=None):
    """`canonical_from_script` output in one person's spelling, punctuation kept."""
    st = st or renderer.style()
    return " ".join(renderer.word(x, st) if x[0].isalpha() or x[0] == "_" else x for x in items)


# ---- Training text --------------------------------------------------------------------------------------------------

# Vulgar words: known (never corrected into something else), never suggested.
OFFENSIVE = """lanja lanjaa lanjakodaka lanjakodka lanjodka lanjakodukulu lamdi lamdikodaka lambdikodaka munda mundakodaka
dengu denga dengay dengey dengeyi dengutha dengutunna dengindi dengulata puku pukulo pooku pukulu modda moddalo madda gudda
guddalo sulli sullilo erripuku erripuk yerripuku erripooka errihook kojja bokka sachinoda""".split()


def read_indictalk(path, script, personas, rng=None, share=1.0):
    """Turns of IndicTalk's Telugu conversations ("Romanized" or "Native" script), one text per turn."""
    import json
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            if f'"Script": "{script}"' not in line[:200]:
                continue
            row = json.loads(line)
            if row["Persona"] not in personas or (rng is not None and rng.random() >= share):
                continue
            for turn in row["Conversation"]:
                yield turn["text"]


SENTENCE_END_RE = re.compile(r"(?<=[.!?\u2026])\s+|\n+")
DROP_RE = re.compile(r"[*_#`]+")


def clean_turn(text):
    """Sentences of one turn, without markdown and with plain hyphens."""
    text = DROP_RE.sub("", text.replace("\u2011", "-").replace("\u2010", "-").replace("\u2013", " , ").replace("\u2014", " , "))
    for s in SENTENCE_END_RE.split(text):
        s = s.strip()
        if s:
            yield s


def chat_lines(path, seed, repeats):
    """The hand-written sentences, each in many people's spellings, alone or run together as in chats."""
    rng = random.Random(seed)
    rend = Renderer(seed + 1)
    chat = read_chat(path)
    pool = [s for w, s in chat for _ in range(w)]
    for w, s in chat:
        for _ in range(int(repeats * w)):
            x, r = s, rng.random()
            if r < 0.12 and x.split()[-1] not in TAILS:
                x += " " + rng.choice(TAILS)
            elif r < 0.32:
                x += " " + rng.choice(pool)
            elif r < 0.37:
                x = rng.choice(["_bro", "_haa", "oorey", "anna", "akka", "sare", "_ok", "maamaa", "_hey", "_hi", "ayyoo"]) + " " + x
            yield rend.sentence(x)


def generated_lines(seed, n_verbs, n_nouns, words_path):
    rng = random.Random(seed)
    rend = Renderer(seed + 1)
    for s in generated_sentences(rng, n_verbs):
        yield rend.sentence(s)
    for s in noun_words(rng, n_nouns, *read_words(words_path)):
        yield rend.sentence(s)


def script_lines(texts, seed, repeats):
    """Telugu-script lines (MASSIVE, Tatoeba, IndicTalk) in several people's spellings."""
    rend = Renderer(seed)
    for text in texts:
        items = canonical_from_script(text)
        for _ in range(repeats):
            yield render_mixed(rend, items)


def unmarked(words):
    """Words the renderer would garble: letters it doesn't know, so English without its "_" ("free") or not canonical."""
    bare = {re.sub(r"[()|]", "", w) for w in words if not w.startswith("_")}
    return sorted(w for w in bare if w != "".join(_PARSE.findall(w)) or w in _ENGLISH)


_ENGLISH = set("you night stop problem minutes morning birthday time phone office movie home late work call message".split())


if __name__ == "__main__":  # checks sound_key against the pairs the Swift twin is tested on, and our own text
    import os
    pairs = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "AereKeyboardTests", "Fixtures", "telugu-sound-keys.tsv")
    rows = [line.rstrip("\n").split("\t") for line in open(pairs, encoding="utf-8") if not line.startswith("#")]
    wrong = [(w, k, sound_key(w)) for w, k in rows if sound_key(w) != k]
    print(f"{len(rows) - len(wrong)}/{len(rows)} sound keys", *wrong)
    here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "langdata")
    text = [x for _, s in read_chat(os.path.join(here, "te.chat.txt")) for w in s.split() for x in w.split("|")]
    bad = unmarked(text + [w for part in read_words(os.path.join(here, "te.words.txt")) for w in part] + NOUNS)
    print("English words without their mark:", *(bad or ["none"]))
    raise SystemExit(bool(wrong or bad))
