"""Check physical US key positions in the window-switch test corpus."""

import json
import unicodedata
from pathlib import Path

CASES = Path(__file__).resolve().parent
INITIAL = "r R s e E f a q Q t T d w W c z x v g".split()
VOWEL = "k o i O j p u P h hk ho hl y n nj np nl b m ml l".split()
FINAL = [""] + "r R rt s sw sg e f fr fa fq ft fx fv fg a q qt t T d w c z x v g".split()


def physical_keys(text, language):
    if language not in ("en", "ko"):
        raise ValueError(f"Unknown language {language!r}")
    if not unicodedata.is_normalized("NFC", text):
        raise ValueError(f"Expected composed Hangul in {text!r}")
    keys = []
    for char in text:
        if char.isascii() and char.isprintable() and not (language == "ko" and char.isalpha()):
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


def check_shift_edges(trials):
    modes = {
        "shift-up-space", "shift-space-up-before-f16", "shift-through-f16",
        "space-through-f16", "two-spaces-before-f16", "double-toggle",
        "both-release-left", "both-release-right",
    }
    seen_ids, seen_modes = set(), set()
    for trial in trials:
        case_id, mode, side = trial["id"], trial["mode"], trial["side"]
        if case_id in seen_ids or mode not in modes or side not in {"left", "right"}:
            raise ValueError(f"Invalid Shift case {case_id!r}, {mode!r}, {side!r}")
        seen_ids.add(case_id)
        seen_modes.add(mode)
        source = trial["from"]
        target = "en" if source == "ko" else "ko"
        check(source, trial["sourceBeforeExpected"], trial["sourceBeforeKeys"])
        check(target, trial["targetExpected"], trial["targetKeys"])
        separator = "  " if mode == "two-spaces-before-f16" else " "
        expected = trial["sourceBeforeExpected"] + separator + trial["targetExpected"]
        if mode == "double-toggle":
            check(source, trial["returnExpected"], trial["returnKeys"])
            expected += " " + trial["returnExpected"]
        elif "returnKeys" in trial or "returnExpected" in trial:
            raise ValueError(f"{case_id}: unexpected input after a second F16")
        if trial["expected"] != expected:
            raise ValueError(f"{case_id}: full expected text must be {expected!r}")
        if mode == "two-spaces-before-f16":
            check_period_substitution(trial)
        if mode.startswith("both-release-"):
            # The other Shift stays down across the first target key.
            if mode.endswith(side) or not trial["targetKeys"][0].isupper():
                raise ValueError(f"{case_id}: surviving Shift must produce the first shifted key")
    if seen_modes != modes:
        raise ValueError(f"Missing Shift edge cases: {sorted(modes - seen_modes)}")


def check_period_substitution(trial):
    # An app's observed native control selects the expectation for that field and pace.
    literal = trial["expected"]
    if literal.count("  ") != 1 or literal.replace("  ", ". ") != trial["periodSubstitutionExpected"]:
        raise ValueError(f"Invalid double-space alternatives for {literal!r}")


for sentence in json.loads((CASES / "ime-window-cases.json").read_text(encoding="utf-8")):
    for segment in sentence:
        check(*segment)

for trial in json.loads((CASES / "ime-window-shift-cases.json").read_text(encoding="utf-8")):
    language = trial["lang"]
    check(language, trial["first"], trial["keys"])
    check("ko" if language == "en" else "en", trial["second"], trial["nextKeys"])

shift_edges = json.loads((CASES / "ime-window-shift-edges.json").read_text(encoding="utf-8"))
check_shift_edges(shift_edges)
space_controls = json.loads((CASES / "ime-window-space-controls.json").read_text(encoding="utf-8"))
for control in space_controls:
    check(control["lang"], control["expected"], control["keys"])
    check_period_substitution(control)
    if control["spaceGapsMs"] != [20, 650]:
        raise ValueError("Expected a fast and a deliberate double-space control")
if {c["lang"] for c in space_controls} != {"en", "ko"}:
    raise ValueError("Double-space controls must cover ABC and two-beolsik")
print(f"window IME corpus: PASS, including {len(shift_edges)} Shift edge cases and "
      f"{sum(len(c['spaceGapsMs']) for c in space_controls)} double-space controls")
