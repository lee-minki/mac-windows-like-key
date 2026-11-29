"""Check physical US key positions in the window-switch test corpus."""

import json
from pathlib import Path

CASES = Path(__file__).resolve().parent
INITIAL = "r R s e E f a q Q t T d w W c z x v g".split()
VOWEL = "k o i O j p u P h hk ho hl y n nj np nl b m ml l".split()
FINAL = [""] + "r R rt s sw sg e f fr fa fq ft fx fv fg a q qt t T d w c z x v g".split()


def physical_keys(text, language):
    if language not in ("en", "ko"):
        raise ValueError(f"Unknown language {language!r}")
    keys = []
    for char in text:
        if char.isascii() and char.isprintable():
            keys.append(char)
        elif language == "ko" and "가" <= char <= "힣":
            syllable = ord(char) - ord("가")
            initial, remainder = divmod(syllable, len(VOWEL) * len(FINAL))
            vowel, final = divmod(remainder, len(FINAL))
            keys.extend([INITIAL[initial], VOWEL[vowel], FINAL[final]])
        else:
            raise ValueError(f"Unsupported input {char!r} in {language}")
    return "".join(keys)


def check(language, text, keys):
    expected = physical_keys(text, language)
    if expected != keys:
        raise ValueError(f"{text!r}: expected {expected!r}, fixture contains {keys!r}")


for sentence in json.loads((CASES / "ime-window-cases.json").read_text(encoding="utf-8")):
    for segment in sentence:
        check(*segment)

for trial in json.loads((CASES / "ime-window-shift-cases.json").read_text(encoding="utf-8")):
    language = trial["lang"]
    check(language, trial["first"], trial["keys"])
    check("ko" if language == "en" else "en", trial["second"], trial["nextKeys"])

print("window IME corpus: PASS")
