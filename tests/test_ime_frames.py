import unittest
import unicodedata

from classify_ime_frames import CASES, classify, scalars


def trace(expected="테.", final=None, post=None, commit=None):
    keys, initial, syllable = CASES[expected]
    final = expected if final is None else final
    rows = []

    def record(kind, value, **extra):
        rows.append(dict(field="origin", ms=len(rows) * 5, kind=kind, value=value,
                         visibility="visible", **extra))

    for index, key in enumerate(keys):
        record("physical-keydown", "" if index == 0 else initial if index == 1 else syllable,
               code="Period" if key == "." else "Key" + key.upper(), shift=key.isupper())
        if index == 0:
            record("frame", initial)
        if index == 1:
            for item in [syllable] if post is None else post:
                record("frame", item)
        if key == ".":
            record("compositionend", final.removesuffix("."), composed=expected[:-1] if commit is None else commit)
    record("settled", final)
    return rows


class FrameEvidenceTests(unittest.TestCase):
    def test_normal_initial_then_composed_first_vowel(self):
        for expected, (_, _, first) in CASES.items():
            with self.subTest(expected=expected):
                trial, = classify(trace(expected), "origin", expected)
                self.assertEqual(trial["preVowelFrames"][0]["state"], "normal-initial")
                self.assertEqual(trial["postVowelFrames"][0]["scalars"], scalars(first))
                self.assertEqual(trial["postVowelFrames"][0]["state"], "exact")
                self.assertEqual((trial["compositionEndMatch"], trial["final"]), ("exact", "exact"))

    def test_prepaint_observation_and_committed_content_are_independent(self):
        trial, = classify(trace(post=["ㅌ", "ㅌㅔ", "테"], commit="ㅌㅔ"), "origin", "테.")
        self.assertEqual([r["state"] for r in trial["postVowelFrames"]],
                         ["initial-still-present", "compatibility-jamo", "exact"])
        self.assertEqual(trial["compositionEndMatch"], "compatibility-jamo")
        self.assertEqual(trial["compositionEnds"][0]["dataScalars"], ["U+314C", "U+3154"])
        self.assertEqual(trial["final"], "exact")

    def test_final_text_and_exact_unicode(self):
        outcomes = {"ㅌㅔ.": "compatibility-jamo", "테 .": "extra-space", "ㅌ.": "missing-content",
                    ".": "missing-content", "": "missing-content", "페.": "different-text",
                    unicodedata.normalize("NFD", "테."): "canonical-equivalent"}
        for value, state in outcomes.items():
            with self.subTest(value=value):
                trial, = classify(trace(final=value), "origin", "테.")
                self.assertEqual(trial["final"], state)
                self.assertEqual(trial["settledScalars"], scalars(value))

    def test_unobserved_frames_or_edges_and_field_scope(self):
        rows = trace()
        rows[3]["visibility"] = "hidden"  # sole frame after the vowel
        rows = [row for row in rows if row["kind"] not in {"settled", "compositionend"}]
        trial, = classify(rows, "origin", "테.")
        self.assertEqual(trial["postVowelFrames"], [])
        self.assertEqual((trial["compositionEndMatch"], trial["final"]), ("unobserved", "unobserved"))
        rows[2]["field"] = "interruption"  # vowel reached the other dummy field
        self.assertEqual(classify(rows, "origin", "테."), [])
        self.assertEqual(classify(rows, "interruption", "테."), [])


if __name__ == "__main__":
    unittest.main()
