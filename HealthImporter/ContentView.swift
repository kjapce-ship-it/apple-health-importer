import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var vm = ImportViewModel()
    @State private var showPicker = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                statusCard
                if !vm.topTypes.isEmpty { typesCard }
                actions
                logView
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("健康导入（自制）v1.9")
        }
        .fileImporter(isPresented: $showPicker,
                      allowedContentTypes: [.xml],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                vm.didPick(url)
            }
        }
        .onChange(of: vm.isImporting) { _, importing in
            UIApplication.shared.isIdleTimerDisabled = importing
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(vm.fileName ?? "尚未选择文件")
                .font(.headline)
                .lineLimit(2)
            Text(vm.statusText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if vm.isWorking {
                ProgressView(value: vm.progressFraction)
                Text("已解析 \(vm.progress.parsed) · 已写入 \(vm.progress.saved) · 跳过 \(vm.progress.skipped) · 失败 \(vm.progress.failed)")
                    .font(.caption)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var typesCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("扫描到的主要类型").font(.subheadline).bold()
            ForEach(vm.topTypes, id: \.0) { item in
                HStack {
                    Text(item.0).font(.caption).lineLimit(1)
                    Spacer()
                    Text("\(item.1)").font(.caption).monospacedDigit()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var actions: some View {
        VStack(spacing: 10) {
            Button("1 · 选择 XML 文件") { showPicker = true }
                .buttonStyle(.bordered)
                .disabled(vm.isWorking)
            Button("2 · 扫描这个文件") { vm.scan() }
                .buttonStyle(.bordered)
                .disabled(vm.fileURL == nil || vm.isWorking)
            Button(vm.currentFileImported ? "3 · 这个文件已导入 ✓" : "3 · 授权并开始导入") { vm.authorizeAndImport() }
                .buttonStyle(.borderedProminent)
                .disabled(!vm.scanned || vm.isWorking || vm.currentFileImported)
            Text("同一个文件不要重复导入，会产生重复数据。\n回滚：健康 App → 头像 → App → 健康导入（自制）→ 删除全部数据。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var logView: some View {
        ScrollView {
            Text(vm.log)
                .font(.caption2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 110)
        .padding(8)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
    }
}

@MainActor
final class ImportViewModel: ObservableObject {
    @Published var fileURL: URL?
    @Published var fileName: String?
    @Published var statusText: String = "先在 Mac 上把分块 zip 解压成 .xml，再传到手机选它。"
    @Published var progress = HealthImporter.Progress()
    @Published var topTypes: [(String, Int)] = []
    @Published var scanned = false
    @Published var isWorking = false
    @Published var isImporting = false
    @Published var log = ""
    /// Files that already completed an import in this app install. Button 3 is
    /// locked for them so a second tap can never write the same chunk twice.
    @Published var importedFiles: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "importedFiles") ?? [])
    var currentFileImported: Bool {
        guard let fileName else { return false }
        return importedFiles.contains(fileName)
    }

    private let importer = HealthImporter()
    var progressFraction: Double {
        // Indeterminate-ish: fraction of parsed that reached a terminal state is not
        // known up front; show saved+skipped+failed over parsed as a lower bound pulse.
        guard progress.parsed > 0 else { return 0 }
        return min(1.0, Double(progress.saved + progress.skipped + progress.failed + progress.resumed) / Double(progress.parsed))
    }

    init() {
        // v1.3: wipe everything and do one clean pass.
        // Clear the import lock and all resume points once, so every chunk
        // can be imported fresh; the lock rebuilds as chunks complete.
        if UserDefaults.standard.object(forKey: "v13reset") == nil {
            UserDefaults.standard.removeObject(forKey: "importedFiles")
            for i in 0...11 {
                UserDefaults.standard.removeObject(forKey: "partial_export\(i).xml")
            }
            UserDefaults.standard.set(true, forKey: "v13reset")
            importedFiles = []
        }
        // v1.9: clear the locks once more, so a chunk that finished but
        // stayed unlocked after probe timeouts — or a deliberate from-scratch redo
        // after deleting the app's data in the Health app — can be run
        // again. Sync identifiers make any accidental re-run harmless.
        if UserDefaults.standard.object(forKey: "v18reset") == nil {
            UserDefaults.standard.removeObject(forKey: "importedFiles")
            for i in 0...11 {
                UserDefaults.standard.removeObject(forKey: "partial_export\(i).xml")
            }
            UserDefaults.standard.set(true, forKey: "v18reset")
            importedFiles = []
        }
        importer.onProgress = { [weak self] p in
            self?.progress = p
        }
    }

    func didPick(_ url: URL) {
        fileURL = url
        fileName = url.lastPathComponent
        scanned = false
        topTypes = []
        progress = HealthImporter.Progress()
        let partial = UserDefaults.standard.integer(forKey: "partial_\(url.lastPathComponent)")
        statusText = currentFileImported
            ? "这个文件已经导入过了，不要重复导入。换一个文件。"
            : (partial > 0
                ? "这个文件上次导到第 \(partial) 条中断，扫描后点导入会自动续上。"
                : "已选择，点第 2 步扫描。")
        appendLog("选择文件: \(url.lastPathComponent)")
    }

    func scan() {
        guard let url = fileURL else { return }
        isWorking = true
        statusText = "扫描中…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            self.importer.scan(url: url)
            let counts = self.importer.typeCounts
            let total = counts.values.reduce(0, +)
            let top = counts.sorted { $0.value > $1.value }.prefix(10).map { ($0.key, $0.value) }
            DispatchQueue.main.async {
                self.topTypes = Array(top)
                self.scanned = true
                self.isWorking = false
                self.statusText = "扫描完成：共 \(total) 条记录。点第 3 步导入。"
                self.appendLog("扫描完成，共 \(total) 条，类型 \(counts.count) 种。")
            }
        }
    }

    func authorizeAndImport() {
        guard let url = fileURL, !currentFileImported, !isWorking else { return }
        isWorking = true
        statusText = "等待授权…"
        let name = self.fileName ?? ""
        var partial = UserDefaults.standard.integer(forKey: "partial_\(name)")
        // A resume point that already covers the whole scan means the file
        // finished a full pass but stayed unlocked (probe timeouts). Reset it so the re-run is a fresh full pass: sync
        // identifiers make re-saving old records a no-op, and any type
        // that authorizes this time gets its records in.
        let scannedTotal = importer.typeCounts.values.reduce(0, +)
        if partial > 0, scannedTotal > 0, partial >= scannedTotal {
            UserDefaults.standard.removeObject(forKey: "partial_\(name)")
            partial = 0
            appendLog("该文件上次已跑完整遍，这次从头重导（旧数据靠同步标识去重）。")
        }
        importer.chunkTag = name.replacingOccurrences(of: ".xml", with: "")
        importer.resumeOffset = partial
        importer.onPrefix = { abs in
            UserDefaults.standard.set(abs, forKey: "partial_\(name)")
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            // v1.6: authorization probes through AuthGuard and bisects
            // around any system-reserved type instead of crashing.
            let accepted = self.importer.authorizeAll()
            for line in self.importer.authReport {
                DispatchQueue.main.async { self.appendLog(line) }
            }
            guard accepted else {
                DispatchQueue.main.async {
                    self.isWorking = false
                    self.statusText = "授权未通过，无法写入。"
                }
                return
            }
            let excluded = self.importer.excludedIdentifiers
            DispatchQueue.main.async {
                if !excluded.isEmpty {
                    let names = excluded.sorted().map {
                        $0.replacingOccurrences(of: "HKQuantityTypeIdentifier", with: "")
                            .replacingOccurrences(of: "HKCategoryTypeIdentifier", with: "")
                    }.joined(separator: ", ")
                    self.appendLog("系统禁止写入，已自动排除: \(names)")
                }
                self.isImporting = true
                self.statusText = "导入中，保持应用在前台、屏幕常亮…"
                self.appendLog("开始导入。")
                if partial > 0 {
                    self.appendLog("从上次中断处续导：跳过前 \(partial) 条。")
                }
            }
            self.importer.write(url: url)
            let p = self.importer.progress
            DispatchQueue.main.async {
                self.isWorking = false
                self.isImporting = false
                let timedOut = self.importer.hadTimeoutExclusion
                if let name = self.fileName, !timedOut {
                    self.importedFiles.insert(name)
                    UserDefaults.standard.set(Array(self.importedFiles), forKey: "importedFiles")
                    UserDefaults.standard.removeObject(forKey: "partial_\(name)")
                }
                let resumedNote = p.resumed > 0 ? "（含续导跳过 \(p.resumed) 条）" : ""
                let timeoutNote = timedOut ? "有类型试探超时被跳过，本文件未上锁，之后可重导。" : ""
                self.statusText = "导入结束：写入 \(p.saved)，跳过 \(p.skipped)，失败 \(p.failed)\(resumedNote)。\(timeoutNote)去健康 App 核对。"
                self.appendLog("结束。写入 \(p.saved) / 跳过 \(p.skipped) / 失败 \(p.failed) / 续导 \(p.resumed) \(p.note)")
            }
        }
    }

    private func appendLog(_ line: String) {
        log += line + "\n"
    }
}
