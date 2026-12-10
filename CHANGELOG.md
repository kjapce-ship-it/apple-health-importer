# Changelog

Every version below fixed a failure that was seen on a real iPhone.

## [1.9.0] - 2026-12-10: first public release
- Xcode project: no team ID. The bundle ID is `com.local.healthimporter.$(DEVELOPMENT_TEAM)`, so anyone can sign it
  with a free account.
- New `tools/healthxml.py`: a type × unit census that predicts written/skipped counts with the app's rules,
  and a `split` that filters by source regex and date. Its predictions matched real-device import counts record for record.
- Tests, CI (Python tests + unsigned Xcode build), contribution docs.
- App behaviour unchanged from the build below (only comments were edited). The UI shows "v1.9", build 12.

## 1.9 + Cal fix
- `unit(for:)` accepts `Cal` as kilocalories. Apple exports energy as `Cal`, so all active/basal energy records were being
  skipped silently.

## 1.9
- `mL/min·kg` (export spelling) and `mL/(kg·min)` both map to the VO₂max unit; VO₂max records are now written.

## 1.8
- Every authorization outcome (allowed / denied / threw / timeout), with the system's error text, goes to the in-app log.
- Bulk authorization timeout raised to 120 s with one automatic retry, and the probe timeout to 60 s.
- One-time reset of file locks and resume points. A resume point that covers the whole file restarts a full pass.

## 1.7
- Authorization requests are always sent on the main thread. A sheet requested from a background thread was lost and the app waited forever.
- Every request has a timeout. Suspect types are probed one by one. A file is left unlocked if a probe timed out.

## 1.6
- `AuthGuard` (ObjC `@try/@catch`) catches the "disallowed type" exception and bisects the type set
  to isolate the forbidden types, so the app no longer crashes.

## 1.5
- Prefix guard: only `HKQuantityTypeIdentifier*` / `HKCategoryTypeIdentifier*` may enter authorization and saving.
  Non-sample types such as `HKDataTypeSleepDurationGoal` were crashing the authorization request.

## 1.4
- (Misdiagnosis, kept for the record.) Added the mobility family to the reserved list based on a truncated error message.

## 1.3
- Each sample carries `HKMetadataKeySyncIdentifier = "<file>-<record #>"`, `SyncVersion = 1`, so re-imports never duplicate.

## 1.2
- `AsleepUnspecified` (value 6) is no longer mapped: creating such a sample throws. Async save pipeline with a resume point.

## 1.1
- Reserved-type list kept out of authorization. More units. Imported files are locked against a second run.

## 1.0
- Stream-parse `export.xml`, request authorization, save in batches of 500, show parsed/written/skipped/failed counts.
