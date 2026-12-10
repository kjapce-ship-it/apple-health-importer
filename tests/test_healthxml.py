"""Tests for tools/healthxml.py against a synthetic export (tests/fixtures/sample-export.xml).

The fixture is hand-made, contains no real data, and covers each rule the app
applies. Expected numbers are written next to every record in the generator
comments: 16 records as the app counts them, 9 written and 7 skipped.
"""
import io
import os
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from contextlib import redirect_stdout
from types import SimpleNamespace

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "tools"))
import healthxml  # noqa: E402

FIXTURE = os.path.join(HERE, "fixtures", "sample-export.xml")


def split(out, **kw):
    args = SimpleNamespace(file=FIXTURE, out=out, prefix=kw.pop("prefix", "t"), max=kw.pop("max", 1000),
                           source=kw.pop("source", None), since=kw.pop("since", None), until=kw.pop("until", None))
    buf = io.StringIO()
    with redirect_stdout(buf):
        healthxml.cmd_split(args)
    files = sorted(f for f in os.listdir(out) if f.startswith(args.prefix + "-"))
    return [os.path.join(out, f) for f in files]


def counts(path):
    total, _, verdicts = healthxml.census_streaming(path)
    written = sum(n for (v, _, _), n in verdicts.items() if v == "write")
    return total, written, total - written


class CensusTest(unittest.TestCase):
    def test_totals(self):
        self.assertEqual(counts(FIXTURE), (16, 9, 7))

    def test_skip_reasons(self):
        _, combos, verdicts = healthxml.census_streaming(FIXTURE)
        skipped = {(r.split(":")[0], healthxml.short(t)) for (v, r, t) in verdicts if v == "skip"}
        self.assertIn(("system-reserved type", "AppleStandHour"), skipped)
        self.assertIn(("refused at authorization probe", "AppleExerciseTime"), skipped)
        self.assertIn(("unit not in app table", "EstimatedWorkoutEffortScore"), skipped)
        self.assertIn(("category value not writable/mapped", "SleepAnalysis"), skipped)
        self.assertIn(("system-reserved type", "SleepDurationGoal"), skipped)
        self.assertIn(("bad date", "HeartRate"), skipped)
        self.assertIn(("workout type not mapped", "Workout"), skipped)
        # The Cal fix: energy in "Cal" is written.
        self.assertEqual(combos[("HKQuantityTypeIdentifierActiveEnergyBurned", "Cal")], 1)
        self.assertNotIn(("unit not in app table", "ActiveEnergyBurned"), skipped)

    def test_correlation_children_are_counted(self):
        _, combos, _ = healthxml.census_streaming(FIXTURE)
        self.assertEqual(combos[("HKQuantityTypeIdentifierBloodPressureSystolic", "mmHg")], 1)
        self.assertEqual(combos[("HKQuantityTypeIdentifierBloodPressureDiastolic", "mmHg")], 1)


class SplitTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.out = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def test_split_all_keeps_every_record(self):
        files = split(self.out, max=5)
        self.assertGreater(len(files), 1)
        totals = [counts(f) for f in files]
        self.assertEqual(sum(t[0] for t in totals), 16)
        self.assertEqual(sum(t[1] for t in totals), 9)
        for f in files:  # every chunk is well-formed XML
            ET.parse(f)

    def test_source_regex_catches_non_breaking_space(self):
        watch = split(self.out, prefix="w", source="Watch")
        self.assertEqual(sum(counts(f)[0] for f in watch), 12)
        plain = split(self.out, prefix="p", source="Apple Watch")  # ordinary space: misses the NBSP record
        self.assertEqual(sum(counts(f)[0] for f in plain), 11)

    def test_date_window_is_half_open(self):
        files = split(self.out, source="Watch", since="2026-01-03", until="2026-01-05")
        self.assertEqual(sum(counts(f)[0] for f in files), 7)

    def test_refuses_to_reuse_a_prefix(self):
        split(self.out, prefix="same")
        with self.assertRaises(SystemExit):
            split(self.out, prefix="same")


if __name__ == "__main__":
    unittest.main()
