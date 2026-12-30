import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// One hashed file.
struct HashedFile: Equatable {
    var url: URL
    var relative: String
    var hashes: [HashAlgorithm: Data] = [:]
    var error: String?
    var expected: [ExpectedHash] = []
    var done = false
}

/// One line of the result list: a file's hash for one algorithm, or its error.
struct ChecksumLine: Identifiable, Equatable {
    var id: String
    var file: Int
    var name: String
    var algorithm: HashAlgorithm?
    var algorithmTitle: String
    var hash: String
    var verdict: HashVerdict
    var verdictRank: Int { verdict.rawValue }
}

/// The checksum window: hashes the files (rows appear as each file finishes), compares them with checksum files,
/// sidecar files and the Check box, copies and exports.
final class ChecksumModel: ObservableObject {
    unowned let tool: FileToolsTool
    @Published private(set) var files: [HashedFile] = []
    @Published private(set) var running = false
    @Published private(set) var bytesDone: Int64 = 0
    @Published private(set) var bytesTotal: Int64 = 0
    @Published var status = ""
    /// Set when the window was opened on one checksum file.
    @Published private(set) var checksumFile: URL?
    @Published var check = "" { didSet { if check != oldValue { checkChanged() } } }
    @Published private(set) var checkResult: (text: String, verdict: HashVerdict, line: String?)?
    @Published var selection = Set<String>()
    @Published var exportFormat: String
    @Published private(set) var algorithms: Set<HashAlgorithm> = []
    @Published private(set) var lookupBusy = false
    private var stopFlag = false
    private var statusTimer: Timer?
    private var generation = 0

    init(tool: FileToolsTool) {
        self.tool = tool
        exportFormat = tool.settings.checksums.exportFormat
    }

    var settings: ChecksumSettings { tool.settings.checksums }
    var finished: Bool { !running && !files.isEmpty }

    // MARK: Inputs

    /// Opens files: one checksum file opens in checksum-file mode; folders are walked (links followed only when
    /// selected themselves). Says why when nothing usable was given.
    func open(_ urls: [URL]) {
        let fm = FileManager.default
        var list: [URL] = []
        var expected: [ExpectedHash] = []
        var notes: [String] = []
        let existing = files.map(\.url)
        if existing.isEmpty, urls.count == 1, ChecksumFile.isChecksumFile(urls[0]),
           let size = try? urls[0].resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= ChecksumFile.maxSize,
           let text = (try? String(contentsOf: urls[0], encoding: .utf8)) ?? (try? String(contentsOf: urls[0], encoding: .utf16)) {
            let entries = ChecksumFile.parse(text, fileName: urls[0].lastPathComponent)
            let named = entries.filter { $0.name?.isEmpty == false }
            if !named.isEmpty {
                checksumFile = urls[0]
                let folder = urls[0].deletingLastPathComponent()
                var seen = Set<String>()
                for e in named where seen.insert(e.name!).inserted {
                    list.append(folder.appendingPathComponent(e.name!.replacingOccurrences(of: "\\", with: "/")))
                }
                expected = entries
                if settings.hashChecksumFileToo { list.append(urls[0]) }
                if settings.onlyFileAlgorithm, let algs = Optional(Set(entries.compactMap(\.algorithm))), !algs.isEmpty { algorithms = algs }
            } else {
                notes.append(L("This checksum file lists no file names, so it was hashed as a file itself."))
                list = urls
            }
        } else {
            for u in urls {
                var dir: ObjCBool = false
                guard fm.fileExists(atPath: u.path, isDirectory: &dir) else { notes.append(Lf(L("%@ isn't there any more."), u.lastPathComponent)); continue }
                if dir.boolValue {
                    let e = fm.enumerator(at: u.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [])
                    while let f = e?.nextObject() as? URL {
                        let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                        if v?.isSymbolicLink == true { continue }
                        if v?.isRegularFile == true { list.append(f) }
                    }
                } else { list.append(u.resolvingSymlinksInPath()) }
            }
        }
        if list.isEmpty && existing.isEmpty {
            status = notes.first ?? L("Nothing to hash: no files were given.")
            return
        }
        let all = existing + list
        let common = ChecksumModel.commonFolder(all)
        var new = files
        for u in list where !new.contains(where: { $0.url == u }) {
            new.append(HashedFile(url: u, relative: ChecksumModel.relative(u, to: common, checksumFolder: checksumFile?.deletingLastPathComponent()), expected: expected))
        }
        // Names relative to the common folder of everything shown.
        for i in new.indices where checksumFile == nil { new[i].relative = ChecksumModel.relative(new[i].url, to: common, checksumFolder: nil) }
        files = new
        if algorithms.isEmpty {
            let clip = System.clipboardText
            algorithms = settings.algorithms(clipboard: clip)
        }
        if !notes.isEmpty { status = notes.joined(separator: " ") }
        hashMissing()
    }

    static func commonFolder(_ urls: [URL]) -> String {
        guard var parts = urls.first?.deletingLastPathComponent().pathComponents else { return "/" }
        for u in urls.dropFirst() {
            let p = u.deletingLastPathComponent().pathComponents
            var n = 0
            while n < min(parts.count, p.count) && parts[n] == p[n] { n += 1 }
            parts = Array(parts.prefix(n))
        }
        return NSString.path(withComponents: parts.isEmpty ? ["/"] : parts)
    }

    static func relative(_ u: URL, to folder: String, checksumFolder: URL?) -> String {
        let base = checksumFolder?.path ?? folder
        let p = u.standardizedFileURL.path
        if p.hasPrefix(base == "/" ? "/" : base + "/") { return String(p.dropFirst(base == "/" ? 1 : base.count + 1)) }
        return u.lastPathComponent
    }

    // MARK: Hashing

    /// Calculates what is missing: new files, and algorithms switched on since (no reopening needed).
    func hashMissing() {
        let algs = algorithms
        let todo = files.indices.filter { i in files[i].error == nil && !algs.isSubset(of: Set(files[i].hashes.keys)) }
        guard !todo.isEmpty else { return }
        generation += 1
        let gen = generation
        stopFlag = false
        running = true
        status = L("Processing…")
        bytesDone = 0
        bytesTotal = todo.reduce(0) { $0 + Int64((try? files[$1].url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let sidecar = settings.sidecar
        let jobs = todo.map { (i: $0, url: files[$0].url, need: algs.subtracting(files[$0].hashes.keys)) }
        let work: (@escaping (Int, Result<[HashAlgorithm: Data], Error>, [ExpectedHash]) -> Void, @escaping (Int64) -> Void) -> Void = { [weak self] report, progress in
            var base: Int64 = 0
            for j in jobs {
                if self?.stopFlag ?? true { report(j.i, .failure(ToolboxFileError(L("Stopped before this file was done."))), []); continue }
                let side = sidecar ? ChecksumModel.sidecar(for: j.url) : []
                do {
                    let h = try MultiHasher.hash(file: j.url, algorithms: j.need, progress: { progress(base + $0) }, stop: { self?.stopFlag ?? true })
                    report(j.i, .success(h), side)
                } catch { report(j.i, .failure(error), side) }
                base += Int64((try? j.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        let report: (Int, Result<[HashAlgorithm: Data], Error>, [ExpectedHash]) -> Void = { [weak self] i, r, side in
            guard let self, gen == self.generation, i < self.files.count else { return }
            switch r {
            case .success(let h): self.files[i].hashes.merge(h) { $1 }
            case .failure(let e):
                let ns = e as NSError
                self.files[i].error = ns.code == NSFileReadNoPermissionError ? L("You don't have permission to read it.") : e.localizedDescription
            }
            if !side.isEmpty { self.files[i].expected += side }
            self.files[i].done = true
        }
        let end: () -> Void = { [weak self] in
            guard let self, gen == self.generation else { return }
            self.running = false
            self.status = self.checksumFile != nil ? L("Checksum file") + " · " + L("Done!") : L("Done!")
            self.fillCheckFromClipboard()
            self.checkChanged()
        }
        if System.selfTest {
            work({ i, r, s in report(i, r, s) }, { _ in })
            end()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            work({ i, r, s in DispatchQueue.main.async { report(i, r, s) } }, { b in DispatchQueue.main.async { self?.bytesDone = b } })
            DispatchQueue.main.async { end() }
        }
    }

    func stop() { stopFlag = true }

    /// A same-name checksum file next to a file (`app.dmg.sha256`); hashes without names apply to that file.
    static func sidecar(for url: URL) -> [ExpectedHash] {
        var out: [ExpectedHash] = []
        for ext in ["sha256", "sha512", "sha1", "md5", "sha384", "sha224", "sfv", "hash", "sha256sum", "md5sum"] {
            let side = url.appendingPathExtension(ext)
            guard let size = try? side.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= ChecksumFile.maxSize,
                  let text = try? String(contentsOf: side, encoding: .utf8) else { continue }
            out += ChecksumFile.parse(text, fileName: side.lastPathComponent).map { e in
                var e = e
                if e.name == nil || e.name?.isEmpty == true { e.name = url.lastPathComponent }
                return e
            }
        }
        return out
    }

    /// Settings changed: newly ticked algorithms are calculated for the open window.
    func settingsChanged() {
        let wanted = Set(settings.algorithms)
        if !wanted.isSubset(of: algorithms) {
            algorithms.formUnion(wanted)
            hashMissing()
        }
        objectWillChange.send()
    }

    // MARK: Lines and verdicts

    var lines: [ChecksumLine] {
        var out: [ChecksumLine] = []
        for (fi, f) in files.enumerated() where f.done {
            if let e = f.error {
                out.append(ChecksumLine(id: "\(fi)-error", file: fi, name: f.relative, algorithm: nil, algorithmTitle: L("Error"), hash: e, verdict: .error))
                continue
            }
            for a in HashAlgorithm.allCases.reversed() where algorithms.contains(a) {
                guard let d = f.hashes[a] else { continue }
                let v = ChecksumMatching.verdict(algorithm: a, digest: d, relative: f.relative, expected: f.expected)
                out.append(ChecksumLine(id: "\(fi)-\(a.rawValue)", file: fi, name: f.relative, algorithm: a, algorithmTitle: a.title,
                                        hash: Hex.string(d, upper: settings.upperCase), verdict: v))
            }
        }
        return out
    }

    var summary: ChecksumSummary {
        ChecksumSummary(files.filter(\.done).map { f in
            if f.error != nil { return HashVerdict.error }
            return ChecksumMatching.fileVerdict(f.hashes.map { ChecksumMatching.verdict(algorithm: $0.key, digest: $0.value, relative: f.relative, expected: f.expected) })
        })
    }

    private func checkChanged() {
        let t = check.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { checkResult = nil; return }
        let candidates = lines.compactMap { l -> (index: Int, algorithm: HashAlgorithm, digest: Data)? in
            guard let a = l.algorithm, let d = files[l.file].hashes[a] else { return nil }
            return (l.file, a, d)
        }
        if let hit = ChecksumMatching.find(t, in: candidates) {
            let name = files[hit.index].relative
            let id = "\(hit.index)-\(hit.algorithm.rawValue)"
            selection = [id]
            checkResult = (Lf(L("Matches the %@ of %@"), hit.algorithm.title, name), hit.algorithm.isInsecure ? .insecureMatch : .match, id)
        } else if ChecksumFile.hashes(in: t).isEmpty {
            checkResult = (L("That doesn't look like a hash."), .notChecked, nil)
        } else {
            checkResult = (L("No match found"), .mismatch, nil)
        }
    }

    /// When hashing ends with a hash on the clipboard, it goes into the Check box.
    func fillCheckFromClipboard() {
        guard settings.fillCheckFromClipboard, check.isEmpty, let c = System.clipboardText, c.count <= 300,
              !ChecksumFile.hashes(in: c).isEmpty else { return }
        check = c.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Pasting into the Check box (reformatted when asked; a single hash only when asked).
    func paste(_ text: String) {
        if settings.reformatPaste || settings.singleHashOnly {
            if let r = ChecksumMatching.reformat(text, upper: settings.upperCase, singleOnly: settings.singleHashOnly) { check = r }
            else if settings.singleHashOnly { flash(L("Paste one hash only.")) }
        } else { check = text }
    }

    // MARK: Copying and exporting

    func flash(_ text: String) {
        let before = running ? L("Processing…") : (checksumFile != nil ? L("Checksum file") + " · " + L("Done!") : L("Done!"))
        status = text
        statusTimer?.invalidate()
        if System.selfTest { return }
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in self?.status = before }
    }

    func copy(_ text: String) {
        System.copy(text)
        flash(System.pasteboard.string(forType: .string) == text ? L("Copied") : L("The clipboard couldn't be written."))
    }

    func copyHashes(_ ids: Set<String>) { copy(lines.filter { ids.contains($0.id) && $0.algorithm != nil }.map(\.hash).joined(separator: "\n")) }
    func copyLines(_ ids: Set<String>) {
        copy(lines.filter { ids.contains($0.id) && $0.algorithm != nil }.map { "\($0.hash) *\($0.name)" }.joined(separator: "\n"))
    }
    func copyNames(_ ids: Set<String>) { copy(Array(Set(lines.filter { ids.contains($0.id) }.map(\.name))).sorted().joined(separator: "\n")) }
    func copyAll() { copy(lines.map { "\($0.name)\t\($0.algorithmTitle)\t\($0.hash)" }.joined(separator: "\n")) }

    var exportFormats: [ChecksumFile.ExportFormat] {
        HashAlgorithm.allCases.reversed().filter { algorithms.contains($0) }.map { .plain($0) } + [.corz] + (algorithms.contains(.crc32) ? [.sfv] : [])
    }

    var exportList: [(name: String, hashes: [HashAlgorithm: Data])] { files.filter { $0.error == nil && !$0.hashes.isEmpty }.map { ($0.relative, $0.hashes) } }

    func canExport() -> Bool {
        guard finished, let f = ChecksumFile.ExportFormat.from(id: exportFormat) else { return false }
        return ChecksumFile.canExport(exportList, format: f)
    }

    func exportText() -> String? {
        guard let f = ChecksumFile.ExportFormat.from(id: exportFormat) else { return nil }
        return ChecksumFile.export(exportList, format: f, options: settings.export, appName: AppInfo.name, version: AppInfo.version)
    }

    func chooseFormat(_ id: String) {
        exportFormat = id
        tool.updateChecksums { $0.exportFormat = id }
    }

    func copyExport() { if let t = exportText() { copy(t) } }

    /// Export…: asks for a name (default: the file's name or "checksums"); `nextToFiles` saves in the common folder.
    func export(nextToFiles: Bool) {
        guard let text = exportText(), let f = ChecksumFile.ExportFormat.from(id: exportFormat) else { return }
        let base = files.count == 1 ? files[0].url.lastPathComponent : L("checksums")
        let name = base + "." + f.fileExtension
        let folder = URL(fileURLWithPath: ChecksumModel.commonFolder(files.map(\.url)))
        let target = nextToFiles ? folder.appendingPathComponent(name) : System.chooseSaveURL(name: name, type: nil, start: folder)
        guard let target else { return }
        do { try System.write(Data(text.utf8), to: target); flash(Lf(L("Saved %@"), target.lastPathComponent)) }
        catch { status = error.localizedDescription }
    }

    // MARK: Online lookup

    /// The strongest of SHA-256, SHA-1 and MD5 calculated for every hashed file.
    var lookupAlgorithm: HashAlgorithm? {
        let ok = files.filter { $0.error == nil }
        guard !ok.isEmpty else { return nil }
        return [HashAlgorithm.sha256, .sha1, .md5].first { a in ok.allSatisfy { $0.hashes[a] != nil } }
    }

    /// Opens VirusTotal's report page for each file (after consent; the hash is all that is sent, by your browser).
    func lookUp() {
        guard !settings.lookupDisabled else { status = L("Online lookups are switched off in Settings."); return }
        guard let a = lookupAlgorithm else { status = L("Calculate SHA-256, SHA-1 or MD5 for every file first (Settings › Checksums)."); return }
        if !settings.lookupConsent {
            let r = System.ask("virustotal-consent", title: L("Look these files up on VirusTotal?"),
                               text: L("Your browser opens VirusTotal's page for each file's hash. VirusTotal sees the hash, not the file or its name. Nothing is sent by the app itself."),
                               buttons: [L("Look Up"), L("Cancel")], style: .informational)
            guard r == 0 else { return }
            tool.updateChecksums { $0.lookupConsent = true }
        }
        lookupBusy = true
        for f in files.filter({ $0.error == nil }).prefix(10) {
            if let d = f.hashes[a], let url = URL(string: "https://www.virustotal.com/gui/file/\(Hex.string(d))") { System.open(url) }
        }
        if files.count > 10 { status = L("The first 10 files were opened; select fewer to see the rest.") }
        lookupBusy = false
    }
}

// MARK: - The window

struct ChecksumView: View {
    @ObservedObject var model: ChecksumModel
    @ObservedObject var tool: FileToolsTool
    var close: () -> Void
    @State private var sortOrder = [KeyPathComparator(\ChecksumLine.name)]
    @State private var summaryShown = false
    @State private var columns = TableColumnCustomization<ChecksumLine>()
    @State private var columnsLoaded = false

    var body: some View {
        VStack(spacing: 8) {
            table.frame(minHeight: 140)
            statusLine
            checkBox
            exportRow
            if model.running {
                HStack {
                    ProgressView(value: Double(model.bytesDone), total: Double(max(1, model.bytesTotal)))
                    Button(L("Stop")) { model.stop() }
                }
            }
        }
        .padding(12)
        .onDrop(of: [.fileURL], isTargeted: nil) { p in FileDrops.load(p) { model.open($0) }; return true }
        .background(Button("") { close() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0))
        .onAppear {
            if let c = ChecksumView.decodeColumns(model.settings.columnLayout) { columns = c }
            columnsLoaded = true
        }
        .onChange(of: columns) { _, c in
            guard columnsLoaded, let text = ChecksumView.encodeColumns(c), text != model.settings.columnLayout else { return }
            tool.updateChecksums { $0.columnLayout = text }
        }
    }

    /// Column widths and order are kept between windows (saved with the settings).
    static func encodeColumns(_ c: TableColumnCustomization<ChecksumLine>) -> String? {
        (try? JSONEncoder().encode(c)).flatMap { String(data: $0, encoding: .utf8) }
    }
    static func decodeColumns(_ s: String) -> TableColumnCustomization<ChecksumLine>? {
        guard !s.isEmpty, let d = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TableColumnCustomization<ChecksumLine>.self, from: d)
    }

    var sortedLines: [ChecksumLine] { model.lines.sorted(using: sortOrder) }

    @ViewBuilder var table: some View {
        let font: Font = model.settings.monospaced ? .system(.body, design: .monospaced) : .body
        if model.files.count == 1 {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.files[0].url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                Table(sortedLines, selection: $model.selection, sortOrder: $sortOrder, columnCustomization: $columns) {
                    TableColumn(L("Algorithm"), value: \.algorithmTitle) { l in Text(l.algorithmTitle) }.width(min: 70, ideal: 90, max: 140).customizationID("algorithm")
                    TableColumn(L("Hash"), value: \.verdictRank) { l in hashCell(l, font) }.customizationID("hash")
                }
                .contextMenu(forSelectionType: String.self) { ids in menu(ids) } primaryAction: { ids in model.copyHashes(ids) }
                .onCopyCommand { model.copyHashes(model.selection); return [] }
            }
        } else {
            Table(sortedLines, selection: $model.selection, sortOrder: $sortOrder, columnCustomization: $columns) {
                TableColumn(L("Name"), value: \.name) { l in Text(l.name).lineLimit(1).truncationMode(.middle).help(l.name) }.width(min: 80, ideal: 180).customizationID("name")
                TableColumn(L("Algorithm"), value: \.algorithmTitle) { l in Text(l.algorithmTitle) }.width(min: 70, ideal: 90, max: 140).customizationID("algorithm")
                TableColumn(L("Hash"), value: \.verdictRank) { l in hashCell(l, font) }.customizationID("hash")
            }
            .contextMenu(forSelectionType: String.self) { ids in menu(ids) } primaryAction: { ids in model.copyHashes(ids) }
            .onCopyCommand { model.copyHashes(model.selection); return [] }
        }
    }

    func color(_ v: HashVerdict) -> Color {
        let s = model.settings
        guard s.colorsOn else { return .primary }
        switch v {
        case .match: return Color(nsColor: NSColor(hex: s.colorMatch))
        case .insecureMatch: return Color(nsColor: NSColor(hex: s.colorInsecure))
        case .mismatch: return Color(nsColor: NSColor(hex: s.colorMismatch))
        case .error: return Color(nsColor: NSColor(hex: s.colorError))
        case .notChecked: return .primary
        }
    }

    func hashCell(_ l: ChecksumLine, _ font: Font) -> some View {
        HStack(spacing: 4) {
            if l.verdict != .notChecked { Image(systemName: l.verdict.symbol).foregroundStyle(color(l.verdict)).accessibilityLabel(l.verdict.title) }
            Text(l.hash).font(l.algorithm == nil ? .body : font).foregroundStyle(color(l.verdict)).lineLimit(1).truncationMode(.middle).help(l.hash)
        }
    }

    @ViewBuilder func menu(_ ids: Set<String>) -> some View {
        Button(L("Copy Hash")) { model.copyHashes(ids) }.disabled(ids.isEmpty)
        Button(L("Copy Line")) { model.copyLines(ids) }.disabled(ids.isEmpty)
        Button(L("Copy File Name")) { model.copyNames(ids) }.disabled(ids.isEmpty)
        Divider()
        Button(L("Copy All")) { model.copyAll() }
        if let l = model.lines.first(where: { ids.contains($0.id) }) {
            Button(L("Show in Finder")) { System.reveal(model.files[l.file].url) }
        }
    }

    var statusLine: some View {
        HStack {
            Text(model.status).font(.callout).lineLimit(2)
            Spacer()
            Button(L("Summary")) { summaryShown = true }.disabled(!model.finished)
                .popover(isPresented: $summaryShown) {
                    let s = model.summary
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        GridRow { Label(L("Match"), systemImage: HashVerdict.match.symbol); Text("\(s.match)") }
                        GridRow { Label(L("Mismatch"), systemImage: HashVerdict.mismatch.symbol); Text("\(s.mismatch)") }
                        GridRow { Label(L("Not checked"), systemImage: HashVerdict.notChecked.symbol); Text("\(s.notChecked)") }
                        GridRow { Label(L("Error"), systemImage: HashVerdict.error.symbol); Text("\(s.error)") }
                    }.padding(12)
                }
            if !model.settings.lookupDisabled {
                Button(L("VirusTotal")) { model.lookUp() }.disabled(!model.finished || model.lookupBusy)
                    .help(L("Open each file's report on VirusTotal (only the hash is shown to VirusTotal)"))
            }
            Button { tool.controller?.openSettings("filetools") } label: { Image(systemName: "gearshape") }.accessibilityLabel(L("Settings"))
        }
    }

    var checkBox: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                TextField(L("Check against: paste or type a hash"), text: $model.check)
                    .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(model.checkResult.map { color($0.verdict) } ?? .clear, lineWidth: 2))
                    .disabled(!model.finished)
                    .accessibilityLabel(L("Check against"))
                Button(L("Paste")) { if let t = System.pasteboard.string(forType: .string) { model.paste(t) } }.disabled(!model.finished)
            }
            if let r = model.checkResult {
                Label(r.text, systemImage: r.verdict.symbol).font(.caption).foregroundStyle(color(r.verdict))
            }
        }
    }

    var exportRow: some View {
        HStack {
            Picker(L("Checksum file"), selection: Binding(get: { model.exportFormat }, set: { model.chooseFormat($0) })) {
                ForEach(model.exportFormats, id: \.id) { f in Text(f.title).tag(f.id) }
            }.frame(maxWidth: 320)
            Button(L("Copy")) { model.copyExport() }.disabled(!model.canExport())
            Button(L("Export…")) { model.export(nextToFiles: NSEvent.modifierFlags.contains(.option)) }.disabled(!model.canExport())
                .help(L("Hold ⌥ to save next to the files without asking"))
        }
    }
}
