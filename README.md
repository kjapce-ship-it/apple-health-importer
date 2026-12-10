# HealthImporter: import an Apple Health `export.xml` back into an iPhone (free, open source)

[![CI](https://github.com/kjapce-ship-it/apple-health-importer/actions/workflows/ci.yml/badge.svg)](https://github.com/kjapce-ship-it/apple-health-importer/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE) ![Platform](https://img.shields.io/badge/platform-iOS%2017%2B-lightgrey) ![HealthKit](https://img.shields.io/badge/HealthKit-write-red)

**[中文说明 → README.zh-CN.md](README.zh-CN.md)**

Apple Health can *export* all your data (`Health app → profile → Export All Health Data`
→ `export.zip` containing `export.xml`), but Apple offers **no way to import it back**.
HealthImporter is a minimal iOS app that streams that XML and writes the records back
into HealthKit on the phone you install it on. It's free and open source, needs only a free
Apple ID to build, and does no networking.

**Built and debugged on real iPhones and a real Apple Watch, not a simulator.** It has been used for large full-history imports
with **zero failed writes**, and every chunk was reconciled record by record
(`scanned = written + skipped + failed`). Every bug in the [changelog](CHANGELOG.md) was found on a real device.

## When to use it

- Your health history is on a different Apple ID or device than the one you need it on, and iCloud
  Health sync can't move it (sync only follows the same Apple ID).
- You want to restore an `export.xml` without paying for a commercial importer. Paid importers hit the same
  HealthKit write restrictions listed below.

**Not a fit** if both phones can use the same Apple ID. iCloud Health sync is simpler and keeps
the original sources.

## What can and cannot be written (measured on devices)

All raw sample types go in. The ones that don't are types HealthKit does not let any third-party app write.
Asking for permission to write them throws an exception.

| Result | Types |
|---|---|
| ✅ Written | Heart rate, resting HR, HRV, SpO₂, respiratory rate, steps, walking/running distance, active & basal energy, sleep stages (in bed / asleep / awake / core / deep / REM), body mass, VO₂max, physical effort, blood pressure, glucose, body temperature, workouts (type, duration, energy, distance) |
| ❌ System-derived / reserved | Walking speed, step length, double support %, asymmetry %, stand time, **exercise time**, **walking HR average**, time in daylight, stair speed, wrist temperature, environmental/headphone audio exposure, audio exposure events, environmental sound reduction, handwashing, **stand hour**, sleeping breathing disturbances, AFib burden, walking steadiness |
| ❌ Read-only category values | Sleep `AsleepUnspecified` (value 6), mindful session `NotApplicable` |
| ❌ Not samples | `HKDataTypeSleepDurationGoal`, `HKDataTypeIdentifierAudiogram` |
| ❌ Not in the Record stream / no API | Activity ring summaries, awards, workout GPS routes, ECG waveforms, Health profile fields (birthday, sex, blood type). Enter the profile fields by hand. |

What you lose is derived values (the system recalculates them for new data). The raw measurements all go in.

Also note:
- Imported samples show **this app** as their source (device = none). Per-sample extras such as HRV
  beat-to-beat lists are not carried over.
- Everything the app writes can be removed in one tap (see [Rollback](#rollback)).

## Quick start

You need a Mac with Xcode (free), a free Apple ID, a USB cable, and Python 3 for the helper script.

### 1. Export and prepare the XML (on the Mac)

1. On the source iPhone: Health → profile picture → **Export All Health Data**. AirDrop `export.zip` to the Mac and unzip it.
   Use the main XML (`export.xml`; on a Chinese-language system it is `导出.xml`). **Ignore `export_cda.xml`**: it's a duplicate in clinical format.
2. **Census first.** This predicts exactly what the app will write and skip, using the same rules as the app:
   ```bash
   python3 tools/healthxml.py census export.xml
   ```
   If it reports `units the app does not know`, those records will be skipped silently. Add the unit to
   `unit(for:)` in `HealthImporter/HealthImporter.swift` first. That is how the `Cal` (energy) bug was found.
3. **Split into chunks.** Smaller files give you checkpoints and faster retries. Optional filters let you pick one source and a date range:
   ```bash
   # whole history, ~200k records per file
   python3 tools/healthxml.py split export.xml --out chunks --prefix 2025a
   # only Apple Watch records from a date range (end date is exclusive)
   python3 tools/healthxml.py split export.xml --out chunks --prefix watch-mar \
           --source 'Watch' --since 2025-03-01 --until 2025-04-01
   ```
   Match the source with a regex, not a plain substring. Device names can contain a **non-breaking
   space** (`Apple Watch`), and a plain `"Apple Watch"` match silently misses those records.

### 2. Build and install (Xcode, free Personal Team)

1. Open `HealthImporter.xcodeproj`.
2. Target **HealthImporter → Signing & Capabilities**: tick *Automatically manage signing* and pick your **Team**.
   With no team listed, use *Add an Account* to sign in with any Apple ID. Check that the **HealthKit** capability is listed.
   The bundle ID ends with your team ID automatically, so it never clashes with anyone else's.
3. Connect the iPhone, select it as the run destination, and press **▶ Run**.
   The first time, you'll need **Developer Mode** on the phone (Settings → Privacy & Security), and you'll need to trust your developer certificate
   (Settings → General → VPN & Device Management).
4. Use the Xcode GUI. `xcodebuild` over SSH fails to sign (`errSecInternalComponent`) because the session can't use the
   login keychain.
5. Apps signed with a free account stop launching after 7 days. The data you imported stays. Re-run from Xcode if you need the app again.

### 3. Import

1. Put the chunk files on the phone. The reliable path is **AirDrop to the iPhone → Files → Downloads**. The app's own container
   is not visible in Files.
2. Start with the **smallest chunk** to prove the whole chain works, then do the rest.
3. For each file: force-quit and reopen the app → **1 · Select XML** → **2 · Scan** → **3 · Authorize & import**.
   Turn on every type on the permission sheet. Tap import **once**. Keep the app in the foreground; the screen stays awake.
4. When it ends, check `scanned = written + skipped + failed` against the census prediction. Every skipped record should be
   explained by a type you saw in the census. If there is an unexplained gap, stop and investigate before importing the next file.

### Rollback

Health app → profile picture → **Apps** → *健康导入* (this app) → **Delete All Data**.
This removes only what this app wrote. Deleting the app itself does **not** delete the data.

## The rules that keep it safe

- **Idempotent by design.** Every sample carries `HKMetadataKeySyncIdentifier = "<file name>-<record #>"` and
  `SyncVersion = 1`. **Re-importing the same file never creates duplicates**, so after a crash or stall you just run it again.
- Because the identifier is built from the file name, **never import two differently named files that overlap**, because
  that creates duplicates. **Never reuse a file name for different content**, because HealthKit already has that identifier and
  drops the new record. Use a fresh `--prefix` for every split.
- **Authorization never crashes or hangs the app.** An Objective-C `@try/@catch` (`AuthGuard`) catches the "disallowed type"
  exception and bisects the type set. Requests run on the main thread (sheets requested from a background thread were lost)
  and every request has a timeout. If a type timed out, the file is *not* locked, so you can re-run it later.
- If the app says authorization failed without ever showing a sheet, **force-quit and reopen it**. That cleared a stale
  authorization state every time.
- **Import originals only.** If the phone you exported from already holds data that an earlier import put there, that export contains
  a copy of it. Importing the copy again duplicates it. Work out which records are originals, copies and new data
  before you import anything.

## FAQ

**Can I import Apple Health data (export.xml) back into an iPhone?**
Apple provides no import feature. A third-party app can write the records through HealthKit, and this one does it for free.
All raw sample types can be written. System-only types (listed above) cannot be written by any app.

**How do I move Health data to a new iPhone that uses a different Apple ID?**
iCloud Health sync only works within one Apple ID. Export on the old phone, then import with this app on the new phone.

**Will importing twice create duplicates?**
Not for the same file: each sample has a sync identifier built from the file name, so HealthKit de-duplicates it.
Overlapping files with *different* names do create duplicates. Don't import the copy of data you imported earlier.

**Why are "Exercise minutes", "Stand hours", "Walking speed" etc. not imported?**
HealthKit does not let any third-party app write them. Requesting permission throws an exception.
Paid importers hit the same limit.

**Why were my active/resting energy records all skipped?**
Older importer builds didn't know Apple's `Cal` unit. Fixed in this version. Run `tools/healthxml.py census` before importing
to see which units the app would skip.

**Do I need a paid Apple Developer account?**
No. A free Apple ID (Personal Team) in Xcode is enough. The app stops launching after 7 days, but the imported data stays.

**Is my data uploaded anywhere?**
No. The app has no networking code. See [SECURITY.md](SECURITY.md).

## Repository layout

```
HealthImporter/              SwiftUI app (v1.9 + Cal fix)
  HealthImporter.swift       streaming parser, type/unit mapping, auth probing, batched saves
  ContentView.swift          UI + import flow (counts, log, file lock, resume point)
  AuthGuard.h/.m             ObjC @try/@catch around requestAuthorization
HealthImporter.xcodeproj/    Xcode project (no team ID; pick your own)
tools/healthxml.py           census + split helper (Python 3, stdlib only)
tests/                       unit tests on a synthetic export (no real data)
```

The UI text is Chinese, and the buttons are numbered 1-2-3.

## Contributing

Contributions are welcome, from code or from your own import. The most useful report is a real-device run where the
census prediction and the app's counts disagree, because every fix so far started that way.
Read [CONTRIBUTING.md](CONTRIBUTING.md) first. **Never post real health data in issues.**
Ask questions or share how your migration went in [Discussions](https://github.com/kjapce-ship-it/apple-health-importer/discussions).

It's a personal tool kept minimal on purpose, with no guarantees: back up your export first and test with one small chunk.
Not affiliated with Apple. Not medical software.

## License

[MIT](LICENSE)
