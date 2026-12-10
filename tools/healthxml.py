#!/usr/bin/env python3
"""healthxml.py - prepare an Apple Health export.xml for HealthImporter.

Pure standard library, streams the file (GB-sized exports are fine).

  census  Count records by (type x unit) and predict what HealthImporter v1.9
          will write / skip, using the SAME rules as the app (reserved list,
          prefix guard, unit table, category values). Run this BEFORE importing
          and compare the prediction with the app's final counts.

  split   Copy Record / Workout / Correlation elements into smaller chunk files,
          optionally filtered by source name (regex) and start date.

Examples
  python3 tools/healthxml.py census export.xml
  python3 tools/healthxml.py split export.xml --out chunks --prefix 2026a --max 200000
  python3 tools/healthxml.py split export.xml --out chunks --prefix watch-inc \
          --source 'Watch' --since 2025-03-01 --until 2025-04-01

IMPORTANT (sync identifiers): the app tags every sample with
"<file name without .xml>-<record number in file>". Re-importing the SAME file
is harmless (HealthKit de-duplicates). But never import two DIFFERENT files that
cover the same records (duplicates), and never reuse a file name for different
content (HealthKit sees an identifier it already has and drops the new record).
That is why --prefix is required: pick a new prefix for every new split.
"""
import argparse
import collections
import datetime as dt
import os
import re
import sys
import xml.etree.ElementTree as ET

# ---- rules mirrored from HealthImporter/HealthImporter.swift (v1.9) ---------

RESERVED = {
    "HKCategoryTypeIdentifierHandwashingEvent",
    "HKCategoryTypeIdentifierAudioExposureEvent",
    "HKCategoryTypeIdentifierAppleStandHour",
    "HKQuantityTypeIdentifierEnvironmentalAudioExposure",
    "HKQuantityTypeIdentifierHeadphoneAudioExposure",
    "HKQuantityTypeIdentifierEnvironmentalSoundReduction",
    "HKQuantityTypeIdentifierAppleSleepingBreathingDisturbances",
    "HKQuantityTypeIdentifierAtrialFibrillationBurden",
    "HKQuantityTypeIdentifierAppleWalkingSteadiness",
    "HKQuantityTypeIdentifierWalkingSpeed",
    "HKQuantityTypeIdentifierWalkingStepLength",
    "HKQuantityTypeIdentifierWalkingAsymmetryPercentage",
    "HKQuantityTypeIdentifierWalkingDoubleSupportPercentage",
    "HKQuantityTypeIdentifierAppleStandTime",
    "HKQuantityTypeIdentifierTimeInDaylight",
    "HKQuantityTypeIdentifierStairAscentSpeed",
    "HKQuantityTypeIdentifierStairDescentSpeed",
    "HKQuantityTypeIdentifierAppleSleepingWristTemperature",
    "HKQuantityTypeIdentifierHeartRateRecoveryOneMinute",
    "HKQuantityTypeIdentifierSixMinuteWalkTestDistance",
    "HKDataTypeSleepDurationGoal",
    "HKDataTypeIdentifierAudiogram",
}

# Probed one by one at authorization time. Real-device probing found
# AppleExerciseTime and WalkingHeartRateAverage refused by the system;
# RestingHeartRate and VO2Max were writable.
PROBED_FORBIDDEN = {
    "HKQuantityTypeIdentifierAppleExerciseTime",
    "HKQuantityTypeIdentifierWalkingHeartRateAverage",
}

UNITS = {
    "count", "count/min", "breaths/min", "%", "kcal", "Cal", "kJ", "J",
    "m", "km", "mi", "ft", "in", "cm", "mm", "kg", "g", "mg", "mcg", "ug",
    "lb", "oz", "L", "mL", "mg/dL", "mmol/L", "mmHg", "ms", "s", "sec",
    "min", "hr", "Cel", "degC", "[degF]", "kcal/hr·kg", "W", "m/s",
    "km/hr", "mL/(kg·min)", "mL/min·kg",
}

CATEGORY_NAMES = {
    "HKCategoryValueSleepAnalysisInBed", "HKCategoryValueSleepAnalysisAsleep",
    "HKCategoryValueSleepAnalysisAwake", "HKCategoryValueSleepAnalysisAsleepCore",
    "HKCategoryValueSleepAnalysisAsleepDeep", "HKCategoryValueSleepAnalysisAsleepREM",
    "HKCategoryValueAppleStandHourIdle", "HKCategoryValueAppleStandHourStood",
    "HKCategoryValueMenstrualFlowUnspecified", "HKCategoryValueMenstrualFlowLight",
    "HKCategoryValueMenstrualFlowMedium", "HKCategoryValueMenstrualFlowHeavy",
    "HKCategoryValueMenstrualFlowNone", "HKCategoryValuePresencePresent",
}

WORKOUT_NAMES = {
    "Running", "Walking", "Cycling", "Swimming", "Yoga",
    "TraditionalStrengthTraining", "FunctionalStrengthTraining", "Hiking",
    "Elliptical", "Rowing", "StairClimbing", "HighIntensityIntervalTraining",
    "CrossTraining", "CoreTraining", "Flexibility", "Cooldown", "Dance",
    "Tennis", "Basketball", "Soccer", "Badminton", "TableTennis", "Volleyball",
    "Boxing", "Kickboxing", "MartialArts", "Pilates", "TaiChi", "MindAndBody",
    "Barre", "Climbing", "DownhillSkiing", "CrossCountrySkiing", "Snowboarding",
    "SkatingSports", "SnowSports", "JumpRope", "Stairs", "StepTraining",
    "WheelchairWalkPace", "WheelchairRunPace", "MixedCardio", "Other",
}

DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}(\.\d{3})? [+-]\d{4}$")


def _is_number(s):
    try:
        float(s)
        return True
    except (TypeError, ValueError):
        return False


def predict_record(a):
    """Return (verdict, reason) the way HealthImporter.handleRecord decides.

    Known limitation: the app cannot know whether a type exists in the
    phone's iOS version (HKQuantityType(forIdentifier:) may return nil);
    such records are skipped on device but predicted as written here."""
    t = a.get("type", "")
    if t in RESERVED:
        return "skip", "system-reserved type"
    if t in PROBED_FORBIDDEN:
        return "skip", "refused at authorization probe"
    if not (t.startswith("HKQuantityTypeIdentifier") or t.startswith("HKCategoryTypeIdentifier")):
        return "skip", "not a sample type"
    if not (DATE_RE.match(a.get("startDate", "")) and DATE_RE.match(a.get("endDate", ""))):
        return "skip", "bad date"
    v = a.get("value")
    if t.startswith("HKQuantityTypeIdentifier"):
        if not _is_number(v):
            return "skip", "non-numeric value"
        if a.get("unit") not in UNITS:
            return "skip", "unit not in app table: %r" % a.get("unit")
        return "write", ""
    if v is not None and re.fullmatch(r"[+-]?\d+", v):
        return "write", ""
    if v in CATEGORY_NAMES:
        return "write", ""
    return "skip", "category value not writable/mapped: %s" % v


def predict_workout(a):
    n = a.get("workoutActivityType", "")
    name = n.replace("HKWorkoutActivityType", "", 1) if n.startswith("HKWorkoutActivityType") else None
    if not (name in WORKOUT_NAMES or n.isdigit()):
        return "skip", "workout type not mapped: %s" % n
    if not (DATE_RE.match(a.get("startDate", "")) and DATE_RE.match(a.get("endDate", ""))):
        return "skip", "bad date"
    return "write", ""


def short(t):
    for p in ("HKQuantityTypeIdentifier", "HKCategoryTypeIdentifier", "HKDataType"):
        if t.startswith(p):
            return t[len(p):]
    return t


# ---- census ----------------------------------------------------------------

def census_streaming(path):
    combos = collections.Counter()
    verdicts = collections.Counter()
    total = 0
    ctx = ET.iterparse(path, events=("start", "end"))
    _, root = next(ctx)
    depth = 1
    for event, el in ctx:
        if event == "start":
            depth += 1
            if el.tag == "Record" and "type" in el.attrib:
                a = el.attrib
                total += 1
                combos[(a["type"], a.get("unit", "-"))] += 1
                verdicts[(*predict_record(a), a["type"])] += 1
            elif el.tag == "Workout":
                total += 1
                combos[("Workout", "-")] += 1
                verdicts[(*predict_workout(el.attrib), "Workout")] += 1
        else:
            depth -= 1
            if depth == 1:
                root.clear()  # free each finished top-level element
    return total, combos, verdicts


def cmd_census(args):
    total, combos, verdicts = census_streaming(args.file)
    w = sum(n for (v, _, _), n in verdicts.items() if v == "write")
    s = total - w
    print("file: %s" % args.file)
    print("records (Record + Workout, the app's 'parsed' count): %d" % total)
    print("predicted  write: %d   skip: %d   (failed should be 0)" % (w, s))
    print("\n-- type x unit --")
    for (t, u), n in sorted(combos.items(), key=lambda kv: -kv[1]):
        print("%9d  %-45s %s" % (n, short(t), u))
    print("\n-- predicted skips, by reason --")
    by = collections.defaultdict(list)
    for (v, r, t), n in verdicts.items():
        if v == "skip":
            by[r].append((n, short(t)))
    for r, items in sorted(by.items(), key=lambda kv: -sum(n for n, _ in kv[1])):
        print("%9d  %s" % (sum(n for n, _ in items), r))
        for n, t in sorted(items, reverse=True):
            print("%9s    %d %s" % ("", n, t))
    unknown_units = sorted({u for (t, u) in combos if t.startswith("HKQuantityType") and u not in UNITS
                            and t not in RESERVED and t not in PROBED_FORBIDDEN})
    if unknown_units:
        print("\n!! units the app does not know (records will be skipped silently): %s" % unknown_units)
        print("   add them to unit(for:) in HealthImporter.swift if they are real units.")


# ---- split -----------------------------------------------------------------

def parse_day(s):
    return dt.datetime.strptime(s, "%Y-%m-%d").date()


def record_day(a):
    s = a.get("startDate", "")
    try:
        return dt.datetime.strptime(s[:10], "%Y-%m-%d").date()
    except ValueError:
        return None


def cmd_split(args):
    src = re.compile(args.source) if args.source else None
    since = parse_day(args.since) if args.since else None
    until = parse_day(args.until) if args.until else None  # exclusive
    os.makedirs(args.out, exist_ok=True)

    out = None
    idx = 0
    in_chunk = 0
    written = []
    kept = dropped = 0

    def open_next():
        nonlocal out, idx, in_chunk
        if out:
            out.write("</HealthData>\n")
            out.close()
        name = "%s-%d.xml" % (args.prefix, idx)
        p = os.path.join(args.out, name)
        if os.path.exists(p):
            sys.exit("refusing to overwrite %s (choose a new --prefix)" % p)
        out = open(p, "w", encoding="utf-8")
        out.write('<?xml version="1.0" encoding="UTF-8"?>\n<HealthData>\n')
        written.append([name, 0])
        idx += 1
        in_chunk = 0

    ctx = ET.iterparse(args.file, events=("start", "end"))
    _, root = next(ctx)
    depth = 1
    for event, el in ctx:
        if event == "start":
            depth += 1
            continue
        depth -= 1
        if depth != 1:
            continue
        if el.tag in ("Record", "Workout", "Correlation"):
            a = el.attrib
            ok = True
            if src and not src.search(a.get("sourceName", "")):
                ok = False
            d = record_day(a)
            if ok and since and (d is None or d < since):
                ok = False
            if ok and until and (d is None or d >= until):
                ok = False
            if ok:
                # Records the app will count: the element itself if it is a
                # Record/Workout, plus Records nested inside a Correlation.
                n = 1 if el.tag != "Correlation" else sum(1 for c in el.iter("Record"))
                if out is None or in_chunk + n > args.max:
                    open_next()
                el.tail = "\n"
                out.write(ET.tostring(el, encoding="unicode"))
                in_chunk += n
                written[-1][1] += n
                kept += n
            else:
                dropped += 1
        root.clear()
    if out:
        out.write("</HealthData>\n")
        out.close()
    print("kept %d records (as the app counts them) in %d file(s); %d top-level elements filtered out"
          % (kept, len(written), dropped))
    for name, n in written:
        print("%9d  %s" % (n, os.path.join(args.out, name)))
    print("Import each file once. Re-running the same file is safe; never import "
          "overlapping files with different names.")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("census", help="type x unit census + predicted write/skip")
    c.add_argument("file")
    c.set_defaults(fn=cmd_census)
    s = sub.add_parser("split", help="filter and split into chunk files")
    s.add_argument("file")
    s.add_argument("--out", required=True, help="output folder")
    s.add_argument("--prefix", required=True, help="chunk file name prefix; use a NEW one for every split")
    s.add_argument("--max", type=int, default=200000, help="max records per chunk (default 200000)")
    s.add_argument("--source", help="regex on sourceName, e.g. 'Watch' (beware non-breaking spaces)")
    s.add_argument("--since", help="keep records starting on/after YYYY-MM-DD")
    s.add_argument("--until", help="keep records starting before YYYY-MM-DD (exclusive)")
    s.set_defaults(fn=cmd_split)
    args = ap.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
