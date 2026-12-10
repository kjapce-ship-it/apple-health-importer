import Foundation
import HealthKit

/// Minimal Apple Health export.xml importer.
/// Streams the XML (never loads it whole), converts Record / Workout elements
/// into HealthKit samples and saves them in batches under THIS app as source,
/// so everything written can be removed later from
/// Health app -> profile -> Apps -> this app -> Delete All Data.
final class HealthImporter: NSObject, XMLParserDelegate {

    struct Progress {
        var parsed: Int = 0
        var saved: Int = 0
        var skipped: Int = 0
        var failed: Int = 0
        var resumed: Int = 0
        var note: String = ""
    }

    let store = HKHealthStore()
    var onProgress: ((Progress) -> Void)?

    /// Types Apple reserves for the system: asking HealthKit for write
    /// authorization for any of these throws an exception and kills the app,
    /// and no third-party app may save them. They are counted as skipped.
    static let reservedTypes: Set<String> = [
        "HKCategoryTypeIdentifierHandwashingEvent",
        "HKCategoryTypeIdentifierAudioExposureEvent",
        "HKCategoryTypeIdentifierAppleStandHour",
        "HKQuantityTypeIdentifierEnvironmentalAudioExposure",
        "HKQuantityTypeIdentifierHeadphoneAudioExposure",
        "HKQuantityTypeIdentifierEnvironmentalSoundReduction",
        "HKQuantityTypeIdentifierAppleSleepingBreathingDisturbances",
        "HKQuantityTypeIdentifierAtrialFibrillationBurden",
        "HKQuantityTypeIdentifierAppleWalkingSteadiness",
        // Mobility / derived metrics family: system-computed, and asking to
        // share them throws "Authorization to share the following types is
        // disallowed" on the main thread (caught in the debugger).
        // SixMinuteWalkTestDistance and HeartRateRecoveryOneMinute are
        // included for certainty; they may in fact be writable.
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
        // Not sample types at all (no HKQuantity/HKCategory prefix). The
        // factory methods hand back a pseudo type object for them, it lands
        // in the authorization set, and requestAuthorization throws
        // "Authorization to share the following types is disallowed:
        // HKDataTypeSleepDurationGoal" — this, not the mobility family, was
        // the real cause of the v1.3/v1.4 freeze (the name was truncated in
        // the debugger console). The prefix guard in handleRecord also keeps
        // every future HKDataType* out generically.
        "HKDataTypeSleepDurationGoal",
        "HKDataTypeIdentifierAudiogram",
    ]
    private(set) var reservedSkipped: [String: Int] = [:]

    private enum Mode { case scan, write }
    private var mode: Mode = .scan

    private(set) var progress = Progress()
    private(set) var typeCounts: [String: Int] = [:]
    private(set) var sampleTypes: Set<HKSampleType> = []

    private var buffer: [HKSample] = []
    private let batchSize = 500
    private var lastReport = 0

    // v1.2 resumable pipeline state. Batches are issued in order with at
    // most 3 in flight; a slot is returned directly inside HealthKit's
    // completion (v1.1 signaled via the global dispatch queue after the
    // completion, and that extra hop is where an earlier stall sat).
    // Completions advance an in-order prefix of records guaranteed saved;
    // the view model persists it so a killed run can resume exactly there.
    var resumeOffset = 0
    var onPrefix: ((Int) -> Void)?
    /// v1.3: every sample carries a deterministic sync identifier
    /// ("<chunk>-<record#>"). HealthKit treats a second save with the same
    /// identifier + version as the same sample, so re-running a chunk can
    /// never create duplicates — a stalled import is simply run again.
    var chunkTag = "chunk"
    private func sampleMetadata(index: Int) -> [String: Any] {
        [HKMetadataKeySyncIdentifier: "\(chunkTag)-\(index)",
         HKMetadataKeySyncVersion: 1,
         "HIChunk": chunkTag]
    }
    private var activeResumeOffset = 0
    private var slots = DispatchSemaphore(value: 3)
    private var drainSem = DispatchSemaphore(value: 0)
    private let counterLock = NSLock()
    private var batchSeq = 0
    private var issuedBatches = 0
    private var completedBatches = 0
    private var batchParsedAtIssue: [Int: Int] = [:]
    private var completedSeqs: Set<Int> = []
    private var prefixBatches = 0
    private var prefixRecords = 0
    private var lastReportedPrefix = 0

    // MARK: - Public API

    func scan(url: URL) {
        mode = .scan
        reset()
        runParser(url: url)
    }

    func write(url: URL) {
        mode = .write
        reset(keepTypes: true)
        activeResumeOffset = resumeOffset
        runParser(url: url)
        flush()
        // Drain: wait until every issued batch has completed.
        while true {
            counterLock.lock()
            let done = completedBatches >= issuedBatches
            counterLock.unlock()
            if done { break }
            _ = drainSem.wait(timeout: .now() + 1)
        }
        if !reservedSkipped.isEmpty {
            let list = reservedSkipped.sorted { $0.key < $1.key }
                .map { "\($0.key.replacingOccurrences(of: "HKQuantityTypeIdentifier", with: "").replacingOccurrences(of: "HKCategoryTypeIdentifier", with: ""))×\($0.value)" }
                .joined(separator: ", ")
            progress.note = "系统保留类型已跳过: \(list)"
        }
        report(force: true)
    }

    func requestAuthorization(completion: @escaping (Bool, Error?) -> Void) {
        guard HKHealthStore.isHealthDataAvailable() else {
            completion(false, nil)
            return
        }
        store.requestAuthorization(toShare: sampleTypes, read: []) { ok, err in
            DispatchQueue.main.async { completion(ok, err) }
        }
    }

    /// Types the system refused while probing authorization (v1.6). Their
    /// records are counted as skipped, like the static reserved list, and
    /// the view model logs their names.
    private(set) var excludedIdentifiers: Set<String> = []

    /// Types whose writability is historically uncertain. They are probed
    /// one by one (step 2 of authorizeAll); everything else is treated as
    /// classic-writable and bulk-authorized in a single request.
    static let suspectTypes: Set<String> = [
        "HKQuantityTypeIdentifierAppleExerciseTime",
        "HKQuantityTypeIdentifierWalkingHeartRateAverage",
        "HKQuantityTypeIdentifierRestingHeartRate",
        "HKQuantityTypeIdentifierVO2Max",
    ]

    /// True when a probe hit the timeout and its types were excluded
    /// without a definitive answer; the view model then leaves the chunk
    /// unlocked so it can be re-run later (sync IDs make that safe).
    private(set) var hadTimeoutExclusion = false

    /// Authorize all scanned types without ever crashing or hanging:
    ///  1. Bulk-authorize the classic types in ONE request.
    ///  2. Probe each suspect type individually.
    /// Every request is marshaled to the main queue — v1.6 called from a
    /// background thread and HealthKit lost a sheet, hanging forever —
    /// and every request has a 25 s timeout. AuthGuard (ObjC @try/@catch)
    /// turns the system's disallowed-type exception into a plain result.
    /// Blocks the calling thread; call from a background queue.
    /// Returns false only when nothing at all was authorized.
    func authorizeAll() -> Bool {
        excludedIdentifiers = []
        authReport = []
        hadTimeoutExclusion = false
        let all = sampleTypes.sorted { typeIdentifier(of: $0) < typeIdentifier(of: $1) }
        if all.isEmpty { return true }
        let bulk = all.filter { !Self.suspectTypes.contains(typeIdentifier(of: $0)) }
        let suspects = all.filter { Self.suspectTypes.contains(typeIdentifier(of: $0)) }
        var anyOK = false
        if !bulk.isEmpty {
            // The bulk sheet needs human reaction time: 120 s, and one
            // automatic retry. In v1.7 a 25 s timeout fired while the
            // sheet was still up (a whole file failed with zero writes); a
            // retry after the user answers the orphaned sheet returns
            // instantly because the types are then determined.
            var outcome = requestOnMain(bulk, timeout: 120)
            authReport.append("整批授权（\(bulk.count) 类）：\(describe(outcome))\(errorSuffix(for: outcome))")
            if outcome == .timeout || outcome == .denied {
                outcome = requestOnMain(bulk, timeout: 120)
                authReport.append("整批授权重试：\(describe(outcome))\(errorSuffix(for: outcome))")
            }
            switch outcome {
            case .allowed:
                anyOK = true
            case .threw:
                // A "classic" type threw after all — bisect it.
                if bisectOnMain(bulk) { anyOK = true }
            case .denied:
                break
            case .timeout:
                hadTimeoutExclusion = true
                bulk.forEach { excludedIdentifiers.insert(typeIdentifier(of: $0)) }
            }
        }
        for t in suspects {
            let o = requestOnMain([t], timeout: 60)
            authReport.append("试探 \(typeIdentifier(of: t).replacingOccurrences(of: "HKQuantityTypeIdentifier", with: ""))：\(describe(o))\(errorSuffix(for: o))")
            switch o {
            case .allowed:
                anyOK = true
            case .threw:
                excludedIdentifiers.insert(typeIdentifier(of: t))
            case .timeout:
                excludedIdentifiers.insert(typeIdentifier(of: t))
                hadTimeoutExclusion = true
            case .denied:
                break
            }
        }
        return anyOK
    }

    private func typeIdentifier(of t: HKSampleType) -> String {
        if let q = t as? HKQuantityType { return q.identifier }
        if let c = t as? HKCategoryType { return c.identifier }
        return HKWorkoutTypeIdentifier
    }

    private enum AuthOutcome { case allowed, denied, threw, timeout }

    /// Human-readable authorization outcomes, surfaced in the app log so a
    /// failure says exactly which step did what (v1.7 reported nothing).
    private(set) var authReport: [String] = []

    private func describe(_ o: AuthOutcome) -> String {
        switch o {
        case .allowed: return "通过"
        case .denied: return "未通过（系统返回失败）"
        case .threw: return "抛异常（系统禁止）"
        case .timeout: return "超时"
        }
    }

    /// The system error text from the most recent denied request, if any.
    private var lastAuthError: String?

    private func errorSuffix(for outcome: AuthOutcome) -> String {
        if outcome == .denied, let e = lastAuthError { return "（系统错误：\(e)）" }
        return ""
    }

    private func requestOnMain(_ types: [HKSampleType], timeout: TimeInterval = 25) -> AuthOutcome {
        lastAuthError = nil
        let sem = DispatchSemaphore(value: 0)
        var outcome: AuthOutcome = .timeout
        DispatchQueue.main.async { [self] in
            let called = AuthGuard.tryRequestAuthorization(store, share: Set(types), read: nil) { ok, error in
                outcome = ok ? .allowed : .denied
                if let error { self.lastAuthError = error.localizedDescription }
                sem.signal()
            }
            if !called {
                outcome = .threw
                sem.signal()
            }
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            return .timeout
        }
        return outcome
    }

    private func bisectOnMain(_ types: [HKSampleType]) -> Bool {
        if types.count == 1 {
            excludedIdentifiers.insert(typeIdentifier(of: types[0]))
            return false
        }
        let mid = types.count / 2
        var anyOK = false
        for half in [Array(types[..<mid]), Array(types[mid...])] {
            switch requestOnMain(half) {
            case .allowed:
                anyOK = true
            case .threw:
                if bisectOnMain(half) { anyOK = true }
            case .timeout:
                hadTimeoutExclusion = true
                half.forEach { excludedIdentifiers.insert(typeIdentifier(of: $0)) }
            case .denied:
                break
            }
        }
        return anyOK
    }

    // MARK: - Internals

    private func reset(keepTypes: Bool = false) {
        progress = Progress()
        buffer = []
        lastReport = 0
        reservedSkipped = [:]
        slots = DispatchSemaphore(value: 3)
        drainSem = DispatchSemaphore(value: 0)
        batchSeq = 0
        issuedBatches = 0
        completedBatches = 0
        batchParsedAtIssue = [:]
        completedSeqs = []
        prefixBatches = 0
        prefixRecords = 0
        lastReportedPrefix = 0
        activeResumeOffset = 0
        if !keepTypes {
            typeCounts = [:]
            sampleTypes = []
        }
    }

    private func runParser(url: URL) {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        guard let parser = XMLParser(contentsOf: url) else {
            progress.note = "无法打开文件"
            report(force: true)
            return
        }
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        if !parser.parse() {
            if progress.note.isEmpty {
                progress.note = "解析中断: \(parser.parserError?.localizedDescription ?? "未知错误")"
            }
        }
    }

    // MARK: XMLParserDelegate

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "Record":
            handleRecord(attributeDict)
        case "Workout":
            handleWorkout(attributeDict)
        default:
            break // ActivitySummary / Correlation wrappers: nothing to write directly.
        }
    }

    private func handleRecord(_ a: [String: String]) {
        guard let typeId = a["type"] else { return }
        progress.parsed += 1
        typeCounts[typeId, default: 0] += 1

        let reserved = Self.reservedTypes.contains(typeId)
        // Only genuine sample-type identifiers may enter the authorization
        // set or the save path; anything else (HKDataType*, correlation or
        // workout-event leftovers) is counted as skipped.
        let isQuantityId = typeId.hasPrefix("HKQuantityTypeIdentifier")
        let isCategoryId = typeId.hasPrefix("HKCategoryTypeIdentifier")
        if !reserved {
            if isQuantityId, let qt = quantityType(typeId) { sampleTypes.insert(qt) }
            if isCategoryId, let ct = categoryType(typeId) { sampleTypes.insert(ct) }
        }
        if mode == .scan { report(); return }

        if progress.parsed <= activeResumeOffset {
            progress.resumed += 1
            report(); return
        }

        if reserved || excludedIdentifiers.contains(typeId) {
            progress.skipped += 1
            reservedSkipped[typeId, default: 0] += 1
            report(); return
        }

        guard let start = parseDate(a["startDate"]), let end = parseDate(a["endDate"]) else {
            progress.skipped += 1; report(); return
        }

        if isQuantityId, let qt = quantityType(typeId) {
            guard let raw = a["value"], let value = Double(raw),
                  let unit = unit(for: a["unit"]) else {
                progress.skipped += 1; report(); return
            }
            let sample = HKQuantitySample(type: qt, quantity: HKQuantity(unit: unit, doubleValue: value),
                                          start: start, end: end, device: nil,
                                          metadata: sampleMetadata(index: progress.parsed))
            enqueue(sample)
        } else if isCategoryId, let ct = categoryType(typeId) {
            guard let raw = a["value"], let value = categoryValue(typeId: typeId, raw: raw) else {
                progress.skipped += 1; report(); return
            }
            let sample = HKCategorySample(type: ct, value: value, start: start, end: end,
                                          device: nil,
                                          metadata: sampleMetadata(index: progress.parsed))
            enqueue(sample)
        } else {
            progress.skipped += 1
        }
        report()
    }

    private func handleWorkout(_ a: [String: String]) {
        progress.parsed += 1
        typeCounts["Workout", default: 0] += 1
        if mode == .scan {
            sampleTypes.insert(HKObjectType.workoutType())
            report(); return
        }
        if progress.parsed <= activeResumeOffset {
            progress.resumed += 1
            report(); return
        }
        guard let name = a["workoutActivityType"],
              let activity = workoutActivity(name),
              let start = parseDate(a["startDate"]), let end = parseDate(a["endDate"]) else {
            progress.skipped += 1; report(); return
        }
        var duration: TimeInterval = end.timeIntervalSince(start)
        if let d = a["duration"], let dv = Double(d) {
            switch a["durationUnit"] {
            case "min": duration = dv * 60
            case "hr": duration = dv * 3600
            case "s": duration = dv
            default: break
            }
        }
        var energy: HKQuantity?
        if let e = a["totalEnergyBurned"], let ev = Double(e) {
            let u = (a["totalEnergyBurnedUnit"] == "kJ") ? HKUnit.jouleUnit(with: .kilo) : HKUnit.kilocalorie()
            energy = HKQuantity(unit: u, doubleValue: ev)
        }
        var distance: HKQuantity?
        if let d = a["totalDistance"], let dv = Double(d) {
            let u: HKUnit
            switch a["totalDistanceUnit"] {
            case "km": u = HKUnit.meterUnit(with: .kilo)
            case "mi": u = HKUnit.mile()
            case "m": u = HKUnit.meter()
            default: u = HKUnit.meterUnit(with: .kilo)
            }
            distance = HKQuantity(unit: u, doubleValue: dv)
        }
        let workout = HKWorkout(activityType: activity, start: start, end: end,
                                duration: duration, totalEnergyBurned: energy,
                                totalDistance: distance,
                                metadata: sampleMetadata(index: progress.parsed))
        enqueue(workout)
        report()
    }

    private func enqueue(_ sample: HKSample) {
        buffer.append(sample)
        if buffer.count >= batchSize { flush() }
    }

    private func flush() {
        guard !buffer.isEmpty else { return }
        let batch = buffer
        buffer = []
        slots.wait()
        counterLock.lock()
        let seq = batchSeq; batchSeq += 1
        issuedBatches += 1
        batchParsedAtIssue[seq] = progress.parsed
        counterLock.unlock()
        store.save(batch) { [weak self] ok, _ in
            guard let self else { return }
            self.counterLock.lock()
            if ok {
                self.progress.saved += batch.count
                self.completedSeqs.insert(seq)
            } else {
                self.progress.failed += batch.count
            }
            self.completedBatches += 1
            while self.completedSeqs.contains(self.prefixBatches) {
                self.completedSeqs.remove(self.prefixBatches)
                self.prefixRecords = self.batchParsedAtIssue[self.prefixBatches] ?? self.prefixRecords
                self.prefixBatches += 1
            }
            let absolute = self.activeResumeOffset + self.prefixRecords
            let grew = absolute > self.lastReportedPrefix
            if grew { self.lastReportedPrefix = absolute }
            self.counterLock.unlock()
            if ok && grew { self.onPrefix?(absolute) }
            self.slots.signal()
            self.drainSem.signal()
            self.report(force: true)
        }
    }

    private func report(force: Bool = false) {
        if force || progress.parsed - lastReport >= 1000 {
            lastReport = progress.parsed
            let snapshot = progress
            DispatchQueue.main.async { [weak self] in self?.onProgress?(snapshot) }
        }
    }

    // MARK: - Type / unit / value mapping

    private func quantityType(_ id: String) -> HKQuantityType? {
        HKQuantityType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: id))
    }

    private func categoryType(_ id: String) -> HKCategoryType? {
        HKCategoryType.categoryType(forIdentifier: HKCategoryTypeIdentifier(rawValue: id))
    }

    private func unit(for string: String?) -> HKUnit? {
        guard let s = string, !s.isEmpty else { return nil }
        switch s {
        case "count": return .count()
        case "count/min", "breaths/min": return HKUnit.count().unitDivided(by: .minute())
        case "%": return .percent()
        case "kcal", "Cal": return .kilocalorie()
        case "kJ": return HKUnit.jouleUnit(with: .kilo)
        case "J": return .joule()
        case "m": return .meter()
        case "km": return HKUnit.meterUnit(with: .kilo)
        case "mi": return .mile()
        case "ft": return .foot()
        case "in": return .inch()
        case "cm": return HKUnit.meterUnit(with: .centi)
        case "mm": return HKUnit.meterUnit(with: .milli)
        case "kg": return HKUnit.gramUnit(with: .kilo)
        case "g": return .gram()
        case "mg": return HKUnit.gramUnit(with: .milli)
        case "mcg", "ug": return HKUnit.gramUnit(with: .micro)
        case "lb": return .pound()
        case "oz": return .ounce()
        case "L": return .liter()
        case "mL": return HKUnit.literUnit(with: .milli)
        case "mg/dL": return HKUnit.gramUnit(with: .milli).unitDivided(by: HKUnit.literUnit(with: .deci))
        case "mmol/L": return HKUnit.moleUnit(with: .milli, molarMass: HKUnitMolarMassBloodGlucose)
        case "mmHg": return .millimeterOfMercury()
        case "ms": return HKUnit.secondUnit(with: .milli)
        case "s", "sec": return .second()
        case "min": return .minute()
        case "hr": return .hour()
        case "Cel": return .degreeCelsius()
        case "degC": return .degreeCelsius()
        case "[degF]": return .degreeFahrenheit()
        case "kcal/hr·kg":
            return HKUnit.kilocalorie().unitDivided(
                by: HKUnit.hour().unitMultiplied(by: HKUnit.gramUnit(with: .kilo)))
        case "W": return .watt()
        case "m/s": return HKUnit.meter().unitDivided(by: .second())
        case "km/hr": return HKUnit.meterUnit(with: .kilo).unitDivided(by: .hour())
        case "mL/(kg·min)", "mL/min·kg":
            return HKUnit.literUnit(with: .milli).unitDivided(
                by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute()))
        case "IU/L", "IU": return nil
        default: return nil
        }
    }

    private func categoryValue(typeId: String, raw: String) -> Int? {
        if let v = Int(raw) { return v }
        let named: [String: Int] = [
            // Sleep analysis
            "HKCategoryValueSleepAnalysisInBed": 0,
            "HKCategoryValueSleepAnalysisAsleep": 1,
            "HKCategoryValueSleepAnalysisAwake": 2,
            "HKCategoryValueSleepAnalysisAsleepCore": 3,
            "HKCategoryValueSleepAnalysisAsleepDeep": 4,
            "HKCategoryValueSleepAnalysisAsleepREM": 5,
            // Deliberately NOT mapped: HKCategoryValueSleepAnalysisAsleepUnspecified
            // (=6) and HKCategoryValueNotApplicable. Creating a sample with
            // value 6 throws NSException "Value 6 is not compatible with type
            // HKCategoryTypeIdentifierSleepAnalysis" (caught live in the Xcode
            // debugger). Those records are counted as skipped instead.
            // Apple stand hour
            "HKCategoryValueAppleStandHourIdle": 0,
            "HKCategoryValueAppleStandHourStood": 1,
            // Menstrual flow
            "HKCategoryValueMenstrualFlowUnspecified": 0,
            "HKCategoryValueMenstrualFlowLight": 1,
            "HKCategoryValueMenstrualFlowMedium": 2,
            "HKCategoryValueMenstrualFlowHeavy": 3,
            "HKCategoryValueMenstrualFlowNone": 4,
            // Presence (mindful session etc.)
            "HKCategoryValuePresencePresent": 0,
        ]
        return named[raw]
    }

    private func workoutActivity(_ name: String) -> HKWorkoutActivityType? {
        let map: [String: HKWorkoutActivityType] = [
            "HKWorkoutActivityTypeRunning": .running,
            "HKWorkoutActivityTypeWalking": .walking,
            "HKWorkoutActivityTypeCycling": .cycling,
            "HKWorkoutActivityTypeSwimming": .swimming,
            "HKWorkoutActivityTypeYoga": .yoga,
            "HKWorkoutActivityTypeTraditionalStrengthTraining": .traditionalStrengthTraining,
            "HKWorkoutActivityTypeFunctionalStrengthTraining": .functionalStrengthTraining,
            "HKWorkoutActivityTypeHiking": .hiking,
            "HKWorkoutActivityTypeElliptical": .elliptical,
            "HKWorkoutActivityTypeRowing": .rowing,
            "HKWorkoutActivityTypeStairClimbing": .stairClimbing,
            "HKWorkoutActivityTypeHighIntensityIntervalTraining": .highIntensityIntervalTraining,
            "HKWorkoutActivityTypeCrossTraining": .crossTraining,
            "HKWorkoutActivityTypeCoreTraining": .coreTraining,
            "HKWorkoutActivityTypeFlexibility": .flexibility,
            "HKWorkoutActivityTypeCooldown": .cooldown,
            "HKWorkoutActivityTypeDance": .dance,
            "HKWorkoutActivityTypeTennis": .tennis,
            "HKWorkoutActivityTypeBasketball": .basketball,
            "HKWorkoutActivityTypeSoccer": .soccer,
            "HKWorkoutActivityTypeBadminton": .badminton,
            "HKWorkoutActivityTypeTableTennis": .tableTennis,
            "HKWorkoutActivityTypeVolleyball": .volleyball,
            "HKWorkoutActivityTypeBoxing": .boxing,
            "HKWorkoutActivityTypeKickboxing": .kickboxing,
            "HKWorkoutActivityTypeMartialArts": .martialArts,
            "HKWorkoutActivityTypePilates": .pilates,
            "HKWorkoutActivityTypeTaiChi": .taiChi,
            "HKWorkoutActivityTypeMindAndBody": .mindAndBody,
            "HKWorkoutActivityTypeBarre": .barre,
            "HKWorkoutActivityTypeClimbing": .climbing,
            "HKWorkoutActivityTypeDownhillSkiing": .downhillSkiing,
            "HKWorkoutActivityTypeCrossCountrySkiing": .crossCountrySkiing,
            "HKWorkoutActivityTypeSnowboarding": .snowboarding,
            "HKWorkoutActivityTypeSkatingSports": .skatingSports,
            "HKWorkoutActivityTypeSnowSports": .snowSports,
            "HKWorkoutActivityTypeJumpRope": .jumpRope,
            "HKWorkoutActivityTypeStairs": .stairs,
            "HKWorkoutActivityTypeStepTraining": .stepTraining,
            "HKWorkoutActivityTypeWheelchairWalkPace": .wheelchairWalkPace,
            "HKWorkoutActivityTypeWheelchairRunPace": .wheelchairRunPace,
            "HKWorkoutActivityTypeMixedCardio": .mixedCardio,
            "HKWorkoutActivityTypeOther": .other,
        ]
        if let t = map[name] { return t }
        if let n = UInt(name) { return HKWorkoutActivityType(rawValue: n) }
        return nil
    }

    // MARK: - Dates

    private let dateFormatterA: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return f
    }()

    private let dateFormatterB: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
        return f
    }()

    private func parseDate(_ s: String?) -> Date? {
        guard let s = s else { return nil }
        return dateFormatterA.date(from: s) ?? dateFormatterB.date(from: s)
    }
}
