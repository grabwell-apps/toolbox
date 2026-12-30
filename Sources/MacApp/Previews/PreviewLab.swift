import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers
import WebKit

/// The preview sample window: a sample (or a file you open) on the left, its preview on the right, drawn exactly as
/// the Quick Look extension draws it, with your settings. Edits stay in the window: an opened file is never written.
final class PreviewLab: ObservableObject {
    unowned let tool: PreviewsTool
    @Published private(set) var sampleID = "markdown"
    @Published var text = ""
    @Published private(set) var file: URL?
    /// Bytes of a file that isn't edited as text (3D models, pictures, binaries).
    @Published private(set) var binary: Data?
    @Published private(set) var edited = false
    @Published var appearance: PreviewAppearance = .system { didSet { refresh() } }
    @Published var autoRefresh = true
    @Published private(set) var html = ""
    @Published private(set) var renderMilliseconds = 0
    @Published private(set) var kind = ""
    @Published var message = ""
    @Published var verdict = ""
    private var watch: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    init(tool: PreviewsTool) {
        self.tool = tool
        let s = PreviewSamples.sample("markdown")
        text = s.text
        refresh()
    }

    var sample: PreviewSamples.Sample { PreviewSamples.sample(sampleID) }
    var fileName: String { file?.lastPathComponent ?? sample.fileName }
    var editable: Bool { binary == nil && (file != nil || sample.editable) }
    var characterCount: Int { text.count }

    /// The settings the preview uses: yours, with the window's light/dark choice.
    var renderSettings: PreviewSettings {
        var s = tool.settings
        s.enabled = true
        if appearance != .system { s.appearance = appearance }
        return s
    }

    func refresh() {
        let url = file ?? FileManager.default.temporaryDirectory.appendingPathComponent(sample.fileName)
        let data = binary ?? (file == nil && sampleID == "stl" ? sample.data : Data(text.utf8))
        let started = Date()
        let page = PreviewsTool.render(url: url, data: data, settings: renderSettings)
        renderMilliseconds = max(0, Int(Date().timeIntervalSince(started) * 1000))
        kind = page.kind
        html = page.fallBackToSystem
            ? PreviewLab.systemPage(page.notes.first ?? L("macOS shows its own preview for this file."), settings: renderSettings)
            : page.standalone()
    }

    /// What the window shows where Quick Look would fall back to macOS's own preview.
    static func systemPage(_ why: String, settings: PreviewSettings) -> String {
        let b = PageBuilder(settings: settings, title: "")
        let body = "<div class=\"message\"><p class=\"big\">" + HTML.escape(L("Quick Look shows macOS's own preview for this file.")) + "</p><p>" + HTML.escape(why) + "</p></div>"
        return b.build(body: body, bodyClass: "msg", links: nil)
    }

    func settingsChanged() { refresh() }

    /// Typing in the sample: the preview follows after a short pause (when auto refresh is on).
    func textChanged() {
        edited = true
        guard autoRefresh else { return }
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.refresh() }
        pending = w
        if System.selfTest { w.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w) }
    }

    func pickSample(_ id: String) {
        guard id != sampleID || file != nil else { return }
        if edited && System.ask("previews.replace-sample", title: L("Replace your edited sample?"),
                                text: L("Your changes in the sample window are lost. The file on disk isn't touched either way."),
                                buttons: [L("Replace"), L("Cancel")]) != 0 { return }
        stopWatching()
        file = nil; binary = nil; edited = false; message = ""; verdict = ""
        sampleID = id
        text = sample.text
        refresh()
    }

    /// Opens a file to look at (never written back).
    func open(_ url: URL) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            message = Lf(L("“%@” can't be read: it was moved, or you don't have permission to read it."), url.lastPathComponent)
            return
        }
        stopWatching()
        file = url; edited = false; verdict = ""
        let fam = PreviewFormats.format(forFileName: url.lastPathComponent).family
        if fam == .print3d && url.pathExtension.lowercased() != "gcode" || url.pathExtension.lowercased() == "qoi" || data.count > 2_000_000 {
            binary = data; text = ""
        } else if let t = String(data: data, encoding: .utf8) {
            binary = nil; text = t
        } else {
            binary = data; text = ""
        }
        message = Lf(L("Showing “%@”. Edits here stay in this window."), url.lastPathComponent)
        refresh()
        startWatching(url)
    }

    func reloadFile() { if let f = file { open(f) } }

    /// The opened file changed on disk: reload when it wasn't edited here, ask when it was.
    func fileChangedOnDisk() {
        guard let f = file else { return }
        if !edited { return open(f) }
        let a = System.ask("previews.reload-changed", title: L("The file changed outside the app. Reload it?"),
                           text: Lf(L("“%@” was changed by another app. Reloading replaces your edits in this window."), f.lastPathComponent),
                           buttons: [L("Reload"), L("Keep My Edits")])
        if a == 0 { open(f) }
    }

    private func startWatching(_ url: URL) {
        guard !System.selfTest else { return }
        let fd = Darwin.open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend], queue: .main)
        src.setEventHandler { [weak self] in
            self?.fileChangedOnDisk()
            // Apps that save by replacing the file end the old watch: start again on the new file.
            if src.data.contains(.rename) || src.data.contains(.delete) { self?.stopWatching(); if FileManager.default.fileExists(atPath: url.path) { self?.startWatching(url) } }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watch = src
    }

    private func stopWatching() { watch?.cancel(); watch = nil }

    func revert() {
        if let f = file { return open(f) }
        text = sample.text; edited = false; refresh()
    }

    func exportHTML() {
        let name = (fileName as NSString).deletingPathExtension + ".html"
        guard let url = System.chooseSaveURL(name: name, type: .html) else { return }
        write(Data(html.utf8), to: url)
    }

    func exportSource() {
        guard editable else { return }
        guard let url = System.chooseSaveURL(name: fileName, type: nil) else { return }
        if url.standardizedFileURL == file?.standardizedFileURL {
            message = L("Choose another name: the sample window never replaces the file it shows.")
            return
        }
        write(Data(text.utf8), to: url)
    }

    private func write(_ data: Data, to url: URL) {
        if System.selfTest && !System.isScratch(url) { System.record("write \(url.lastPathComponent)"); return }
        do { try data.write(to: url, options: .atomic); message = Lf(L("Saved “%@”."), url.lastPathComponent) }
        catch { message = Lf(L("Unable to export “%@”: %@"), url.lastPathComponent, error.localizedDescription) }
    }

    func check(_ url: URL) { verdict = PreviewsTool.checkText(url, settings: tool.settings) }

    /// A link clicked in the preview. Web and mail links open; anything else was confirmed in the page's own box
    /// first. Links to other files open them here.
    func follow(_ url: URL) {
        if url.isFileURL {
            if FileManager.default.fileExists(atPath: url.path) { open(url) }
            else { message = Lf(L("There is no file at %@."), url.path) }
            return
        }
        System.open(url)
    }
}

/// The web view the preview is drawn in. Scripts never run; links are handed to the lab.
struct PreviewWebView: NSViewRepresentable {
    let html: String
    var appearance: PreviewAppearance = .system
    var follow: (URL) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(follow: follow) }

    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: PreviewWebView.configuration())
        w.navigationDelegate = context.coordinator
        w.setValue(false, forKey: "drawsBackground")
        return w
    }

    func updateNSView(_ w: WKWebView, context: Context) {
        context.coordinator.follow = follow
        w.appearance = appearance == .system ? nil : NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        if context.coordinator.loaded != html {
            context.coordinator.loaded = html
            w.loadHTMLString(html, baseURL: nil)
        }
    }

    static func configuration() -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.websiteDataStore = .nonPersistent()
        return c
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var follow: (URL) -> Void
        var loaded = ""
        init(follow: @escaping (URL) -> Void) { self.follow = follow }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.cancel) }
            // The page itself and jumps inside it (table of contents, footnotes, the "open this link?" boxes).
            if url.scheme == "about" { return decisionHandler(.allow) }
            if action.navigationType == .linkActivated { follow(url) }
            decisionHandler(.cancel)
        }
    }
}

struct PreviewLabView: View {
    @ObservedObject var lab: PreviewLab
    @ObservedObject var tool: PreviewsTool
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            controls.padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            // Both panes say their own smallest size, so an opened file can't make the window taller than the screen
            // (BUG 59, runs 14-15: with a CSV open the window grew past the Dock and couldn't be made smaller).
            HSplitView {
                editor.frame(minWidth: 220, idealWidth: 420, minHeight: 160, maxHeight: .infinity).clipped()
                PreviewWebView(html: lab.html, appearance: lab.appearance) { lab.follow($0) }
                    .frame(minWidth: 300, minHeight: 160, maxHeight: .infinity).clipped()
                    .accessibilityLabel(L("Preview"))
            }
            .frame(minHeight: 160, maxHeight: .infinity)
            .layoutPriority(-1)
            Divider()
            footer.padding(.horizontal, 12).padding(.vertical, 6)
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            _ = providers.first?.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { lab.open(u) } } }
            return true
        }
        .overlay(dropping ? RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3) : nil)
    }

    var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { sourceControls; Spacer(minLength: 8); lookControls }
            VStack(alignment: .leading, spacing: 6) { HStack(spacing: 10) { sourceControls; Spacer() }; HStack(spacing: 10) { lookControls; Spacer() } }
        }
    }

    var sourceControls: some View {
        Group {
            Picker(L("Sample"), selection: Binding(get: { lab.file == nil ? lab.sampleID : "" }, set: { if !$0.isEmpty { lab.pickSample($0) } })) {
                if lab.file != nil { Text(lab.fileName).tag("") }
                ForEach(PreviewSamples.all, id: \.id) { Text($0.title).tag($0.id) }
            }.frame(maxWidth: 240)
            Button(L("Open File…")) { if let u = System.chooseFiles(title: L("Choose a file to preview"), folders: false).first { lab.open(u) } }
        }
    }

    var lookControls: some View {
        Group {
            Picker(L("Appearance"), selection: $lab.appearance) {
                ForEach(PreviewAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
            }.frame(maxWidth: 230)
            Picker(L("Light"), selection: Binding(get: { tool.settings.themeLight }, set: { v in tool.update { $0.themeLight = v } })) {
                ForEach(tool.settings.allThemes.filter { !$0.dark }) { Text($0.name).tag($0.id) }
            }.frame(maxWidth: 170)
            Picker(L("Dark"), selection: Binding(get: { tool.settings.themeDark }, set: { v in tool.update { $0.themeDark = v } })) {
                ForEach(tool.settings.allThemes.filter(\.dark)) { Text($0.name).tag($0.id) }
            }.frame(maxWidth: 170)
        }
    }

    @ViewBuilder var editor: some View {
        if lab.editable {
            TextEditor(text: Binding(get: { lab.text }, set: { lab.text = $0; lab.textChanged() }))
                .font(.system(size: 12, design: .monospaced))
                .accessibilityLabel(L("Sample text"))
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Label(L("This file isn't edited as text: the preview shows it as it is."), systemImage: "doc")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer()
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !lab.message.isEmpty || !lab.verdict.isEmpty {
                Text(lab.verdict.isEmpty ? lab.message : lab.verdict).font(.caption).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { stats; Spacer(); actions }
                VStack(alignment: .leading, spacing: 4) { stats; HStack(spacing: 10) { actions } }
            }
        }
    }

    var stats: some View {
        HStack(spacing: 10) {
            Toggle(L("Auto refresh"), isOn: $lab.autoRefresh).toggleStyle(.checkbox)
            if !lab.autoRefresh { Button(L("Refresh")) { lab.refresh() } }
            Text(Lf(L("Rendered in %d ms"), lab.renderMilliseconds)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            if lab.editable { Text(Lf(L("%d characters"), lab.characterCount)).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
        }
    }

    var actions: some View {
        HStack(spacing: 8) {
            Button(L("Revert")) { lab.revert() }.disabled(!lab.edited)
            if lab.file != nil { Button(L("Check This File")) { if let f = lab.file { lab.check(f) } } }
            Menu(L("Export")) {
                Button(L("Export Preview as HTML…")) { lab.exportHTML() }
                Button(L("Export Source…")) { lab.exportSource() }.disabled(!lab.editable)
            }.fixedSize()
        }
    }
}
