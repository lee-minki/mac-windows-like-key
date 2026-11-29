"""Classify #composition JSON lines saved from the two-field offline probe."""

import argparse
import json
import sys
import unicodedata
from pathlib import Path

# Physical US positions, initial consonant, marked text after the first vowel.
CASES = {"테.": ("xp.", "ㅌ", "테"), "해봐.": ("goqhk.", "ㅎ", "해"),
         "썼다.": ("TjTek.", "ㅆ", "써"), "값.": ("rkqt.", "ㄱ", "가")}


def scalars(text):
    return [f"U+{ord(char):04X}" for char in text] if text is not None else None


def spelling(value, expected):
    if value == expected:
        return "exact"
    if unicodedata.normalize("NFC", value) == expected:
        return "canonical-equivalent"
    if " " in value and " " not in expected:
        return "extra-space"
    actual = unicodedata.normalize("NFKD", value)
    target = unicodedata.normalize("NFKD", expected)
    if len(actual) < len(target):
        rest = iter(target)
        if all(char in rest for char in actual):
            return "missing-content"
    if any("ㄱ" <= char <= "ㆎ" for char in value):
        return "compatibility-jamo"
    return "different-text"


def classify(samples, field, expected):
    rows = [row for row in samples if row["field"] == field]
    edges = [(idx, row) for idx, row in enumerate(rows) if row["kind"] == "physical-keydown"]
    keys, initial, first_syllable = CASES[expected]
    positions = [("Period" if key == "." else "Key" + key.upper(), key.isupper()) for key in keys]
    trials = []
    for start in range(len(edges) - len(keys) + 1):
        span = edges[start:start + len(keys)]
        if span[0][1]["value"] or [(row["code"], row["shift"]) for _, row in span] != positions:
            continue
        begin, vowel, next_key = (span[index][0] for index in range(3))
        period = span[-1][0]
        end = edges[start + len(keys)][0] if start + len(keys) < len(edges) else len(rows)

        def frames(lo, hi, after_vowel):
            observed = []
            for row in rows[lo:hi]:
                if row["kind"] != "frame" or row["visibility"] != "visible":
                    continue
                value = row["value"]
                if value in (initial, unicodedata.normalize("NFKD", initial)):
                    state = "initial-still-present" if after_vowel else "normal-initial"
                elif not value:
                    state = "empty"
                else:
                    state = spelling(value, first_syllable)
                observed.append({"ms": row["ms"], "scalars": scalars(value), "state": state})
            return observed

        commits = [row for row in rows[begin:end] if row["kind"] == "compositionend"]
        settled = next((row for row in rows[period:end] if row["kind"] == "settled"), None)
        trial = {
            "expected": expected, "field": field,
            "keys": [{"code": row["code"], "shift": row["shift"], "ms": row["ms"]} for _, row in span],
            "preVowelFrames": frames(begin, vowel, False),
            "postVowelFrames": frames(vowel, next_key, True),
            "compositionEnds": [{"ms": row["ms"], "dataScalars": scalars(row["composed"]),
                                 "valueScalars": scalars(row["value"])} for row in commits],
            "compositionEndMatch": "unobserved",
            "settledScalars": scalars(settled["value"]) if settled else None,
            "final": spelling(settled["value"], expected) if settled else "unobserved",
        }
        if commits and all(row["composed"] is not None for row in commits):
            committed = "".join(row["composed"] for row in commits)
            # The punctuation normally arrives outside composition.
            trial["compositionEndMatch"] = spelling(committed, expected if committed.endswith(".") else expected[:-1])
        trials.append(trial)
    return trials


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", help="#composition JSON lines or an array; use - for stdin")
    parser.add_argument("--field", choices=["origin", "interruption"], default="origin")
    parser.add_argument("--expected", choices=CASES, default="테.")
    args = parser.parse_args()
    raw = sys.stdin.read() if args.trace == "-" else Path(args.trace).read_text(encoding="utf-8")
    data = json.loads(raw) if raw.lstrip().startswith("[") else [json.loads(s) for s in raw.splitlines() if s.strip()]
    result = classify(data, args.field, args.expected)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    if not result:
        sys.exit("No complete physical marker sequence starting in an empty dummy field.")
