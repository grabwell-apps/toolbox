import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// Previews' page below the tool's switch. Settings apply at once and reach the next preview (Quick Look reads them
/// each time); an open preview keeps what it showed until it is opened again.
struct PreviewsSettingsPage: View {
    @ObservedObject var tool: PreviewsTool
    @ObservedObject var model: AppModel
    @State private var showTypes = false
    @State private var showLanguages = false
    @State private var verdict = ""
    @State private var dropping = false
    @State private var newOverride = ""

    func set<T>(_ kp: WritableKeyPath<PreviewSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings[keyPath: kp] }, set: { v in tool.update { $0[keyPath: kp] = v } })
    }
    func md<T>(_ kp: WritableKeyPath<MarkdownOptions, T>) -> Binding<T> {
        Binding(get: { tool.settings.markdown[keyPath: kp] }, set: { v in tool.updateMarkdown { $0[keyPath: kp] = v } })
    }
    func note(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    func warning(_ s: String) -> some View {
        Label(s, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !tool.status.isEmpty {
                HStack {
                    Label(tool.status, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("Dismiss")) { tool.status = "" }.buttonStyle(.link)
                }.padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.1)))
            }
            extensionsCard.anchor("previews.extensions")
            checkCard.anchor("previews.check")
            formatsCard.anchor("previews.formats")
            textCard.anchor("previews.text")
            themesCard.anchor("previews.themes")
            markdownCard.anchor("previews.markdown")
            picturesCard.anchor("previews.pictures")
            rulesCard.anchor("previews.rules")
            overridesCard.anchor("previews.overrides")
            advancedCard.anchor("previews.advanced")
            thumbnailsCard.anchor("previews.thumbnails")
        }
        .onAppear { tool.refreshStatus() }
    }

    // MARK: Extensions

    var extensionsCard: some View {
        Card(L("Quick Look extensions"), symbol: "eye") {
            note(L("Press Space on a file in Finder (or use the preview pane and column view) to see our previews. Each family is its own extension, so you can switch one off in System Settings › General › Login Items & Extensions › Quick Look."))
            ForEach(PreviewFamily.allCases, id: \.self) { f in
                statusRow(f.title, tool.status(f), id: System.previewExtensionID(f))
            }
            statusRow(L("Thumbnails in Finder icons"), tool.thumbnailStatus, id: System.thumbnailExtensionID)
            HStack {
                Button(L("Open Login Items & Extensions…")) { System.open(.loginItems) }
                Button(L("Check Again")) { tool.refreshStatus() }.buttonStyle(.link)
            }
            note(L("macOS registers the extensions the first time the app runs from Applications. If you dismissed its warning then, open the app once more from Applications."))
            Divider()
            Text(L("Kept by macOS")).font(.subheadline.bold())
            note(L("No app can take these over; macOS shows its own preview. Open them in the sample window to see ours."))
            ForEach(PreviewFormats.reserved, id: \.what) { r in
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(r.what)  \(r.extensions)").font(.callout)
                    note(r.note)
                }
            }
            Divider()
            othersSection
        }
    }

    func statusRow(_ title: String, _ s: QuickLookExtensionStatus, id: String) -> some View {
        HStack(alignment: .top) {
            Image(systemName: s.symbol).foregroundStyle(s == .on ? .green : .orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.bold())
                Text(s.title).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if s == .off { Button(L("Switch On")) { tool.switchOn(id) } }
        }.accessibilityElement(children: .combine)
    }

    @ViewBuilder var othersSection: some View {
        Text(L("Other previewers on this Mac")).font(.subheadline.bold())
        let competing = tool.others.filter { $0.competes && $0.enabled }
        if tool.others.isEmpty {
            note(L("No other Quick Look previewers were found."))
        } else {
            if !competing.isEmpty {
                warning(L("When several apps preview the same kind of file, macOS picks one. To see ours, switch the others off in Login Items & Extensions › Quick Look."))
            }
            ForEach(tool.others, id: \.bundleID) { o in
                HStack {
                    Image(systemName: o.enabled ? "circle.fill" : "circle").font(.caption2).foregroundStyle(o.competes && o.enabled ? .orange : .secondary)
                    Text(o.bundleID).font(.callout).textSelection(.enabled)
                    Spacer()
                    Text(o.enabled ? (o.competes ? L("May compete") : L("On")) : L("Off")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Check a file

    var checkCard: some View {
        Card(L("Which previewer handles this file?"), symbol: "questionmark.circle") {
            VStack(spacing: 6) {
                Image(systemName: "doc.viewfinder").font(.title2).foregroundStyle(.secondary)
                Text(L("Drop a file here")).font(.callout)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(dropping ? Color.accentColor : Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [5])))
            .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                _ = providers.first?.loadObject(ofClass: URL.self) { u, _ in
                    if let u { DispatchQueue.main.async { verdict = PreviewsTool.checkText(u, settings: tool.settings) } }
                }
                return true
            }
            HStack {
                Button(L("Choose File…")) {
                    if let u = System.chooseFiles(title: L("Choose a file to check"), folders: false).first { verdict = PreviewsTool.checkText(u, settings: tool.settings) }
                }
                Button(L("Open Preview Sample…")) { tool.openLab(nil) }
            }
            if !verdict.isEmpty { Text(verdict).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
        }
    }

    // MARK: Formats

    var formatsCard: some View {
        Card(L("Formats"), symbol: "doc.on.doc") {
            Toggle(L("Show type identifiers"), isOn: $showTypes)
            ForEach(PreviewFamily.allCases, id: \.self) { fam in
                Text(fam.title).font(.subheadline.bold()).padding(.top, 4)
                ForEach(PreviewFormats.formats(in: fam), id: \.id) { f in formatRow(f) }
            }
            note(L("Thumbnails replace Finder's icons with the file's content. Text and code thumbnails are off by default, as they are hard to read at icon size."))
            DisclosureGroup(isExpanded: $showLanguages) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(SyntaxLanguages.all, id: \.id) { l in
                        Toggle(l.name, isOn: Binding(get: { tool.settings.isPreviewOn(l.id) }, set: { v in tool.update { s in
                            s.previewsOff.removeAll { $0 == l.id }; if !v { s.previewsOff.append(l.id) } } }))
                            .toggleStyle(.checkbox).font(.callout)
                    }
                }.padding(.top, 4)
            } label: {
                Text(Lf(L("Languages with colours (%d)"), SyntaxLanguages.all.count)).font(.callout)
            }
        }
    }

    func formatRow(_ f: PreviewFormat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(f.title).font(.callout)
                    Text(f.extensions == ["*"] ? L("Source code (see languages below)") : f.extensions.isEmpty ? L("Files without an extension or known type")
                         : f.extensions.map { "." + $0 }.joined(separator: " "))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle(L("Preview"), isOn: Binding(get: { tool.settings.isPreviewOn(f.id) }, set: { v in tool.update { s in
                    s.previewsOff.removeAll { $0 == f.id }; if !v { s.previewsOff.append(f.id) } } }))
                    .toggleStyle(.checkbox)
                if f.thumbnail || f.family == .code || f.family == .markdown {
                    Toggle(L("Thumbnail"), isOn: Binding(get: { tool.settings.isThumbnailOn(f.id) }, set: { v in tool.update { s in
                        s.thumbnails.removeAll { $0 == f.id }; if v { s.thumbnails.append(f.id) } } }))
                        .toggleStyle(.checkbox)
                } else {
                    Toggle(L("Thumbnail"), isOn: .constant(false)).toggleStyle(.checkbox).disabled(true).hidden()
                }
            }
            if showTypes { Text(f.resolvedTypes(bundleID: AppInfo.bundleID).joined(separator: "  ")).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled) }
            if f.sometimesReserved { note(L("Some macOS versions keep this type for their own preview.")) }
            if f.keptBySystem && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 {
                note(L("This macOS version shows this type with its own built-in preview in Quick Look, even with ours on; no app can take it over. Ours shows in the Preview Sample window."))
            }
        }
    }

    // MARK: Code and text

    var textCard: some View {
        Card(L("Text and code"), symbol: "chevron.left.forwardslash.chevron.right") {
            Picker(L("Appearance"), selection: set(\.appearance)) { ForEach(PreviewAppearance.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("Draw previews as"), selection: set(\.engine)) { ForEach(PreviewEngine.allCases, id: \.self) { Text($0.title).tag($0) } }
            if tool.settings.engine == .richText {
                note(L("Rich text covers code, plain text and Markdown, in one colour scheme (the dark one only when Appearance is Dark). Tables, JSON trees, pictures, 3D models, diagrams, math, custom CSS and following the system's light or dark look need the web page."))
            }
            HStack {
                TextField(L("Font"), text: set(\.font), prompt: Text(L("System monospaced")))
                Stepper(Lf(L("Size: %.0f pt"), tool.settings.fontSize), value: set(\.fontSize), in: 8...36)
            }
            Picker(L("Wrap long lines"), selection: set(\.wrap)) { ForEach(WrapMode.allCases, id: \.self) { Text($0.title).tag($0) } }
            if tool.settings.wrap == .hard {
                Stepper(Lf(L("Wrap at column %d"), tool.settings.wrapColumn), value: set(\.wrapColumn), in: 20...400, step: 10).padding(.leading, 18)
            }
            Toggle(L("Indent wrapped lines"), isOn: set(\.indentWrapped)).disabled(tool.settings.wrap == .none)
            Toggle(L("Still wrap one-line (minified) files"), isOn: set(\.wrapMinified)).disabled(tool.settings.wrap != .none)
            Picker(L("Line numbers"), selection: set(\.lineNumbers)) { ForEach(LineNumbers.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("Tabs"), selection: set(\.tabWidth)) {
                Text(L("Keep tabs")).tag(0)
                ForEach([2, 4, 8], id: \.self) { Text(Lf(L("%d spaces"), $0)).tag($0) }
            }
            Toggle(L("Indent guides"), isOn: set(\.indentGuides))
            Divider()
            Toggle(L("Pretty-print JSON and XML (the file isn't changed)"), isOn: set(\.prettyPrint))
            Toggle(L("Show JSON as a tree you can fold"), isOn: set(\.jsonAsTree))
            Toggle(L("CSV: first row is a header"), isOn: set(\.csvHeaderRow))
            Stepper(Lf(L("CSV: show at most %d rows"), tool.settings.csvRowLimit), value: set(\.csvRowLimit), in: 100...100_000, step: 500)
            Divider()
            Stepper(tool.settings.sizeLimitKB == 0 ? L("Size limit: none") : Lf(L("Size limit: %@"), ByteCountFormatter.string(fromByteCount: Int64(tool.settings.sizeLimitKB) * 1024, countStyle: .binary)),
                    value: set(\.sizeLimitKB), in: 0...262_144, step: 1024)
            note(L("Bigger files show their first part with a line saying so. 0 = no limit."))
            Toggle(L("Convert Windows and old Mac line endings"), isOn: set(\.convertLineEndings))
            Toggle(L("Repair broken UTF-8 (bad bytes shown as �)"), isOn: set(\.repairUTF8))
            Picker(L("Binary files"), selection: set(\.binaries)) { ForEach(BinaryHandling.allCases, id: \.self) { Text($0.title).tag($0) } }
            note(L("Text in unknown encodings is shown as Windows Latin with a line saying so, never as an empty preview."))
        }
    }

    // MARK: Colour schemes

    var themesCard: some View {
        Card(L("Colour schemes for code"), symbol: "paintpalette") {
            Picker(L("Light appearance"), selection: set(\.themeLight)) { ForEach(tool.settings.allThemes.filter { !$0.dark }) { Text($0.name).tag($0.id) } }
            Picker(L("Dark appearance"), selection: set(\.themeDark)) { ForEach(tool.settings.allThemes.filter(\.dark)) { Text($0.name).tag($0.id) } }
            HStack {
                Button(L("Edit Colour Schemes…")) { tool.openThemes() }
                Button(L("Open Preview Sample…")) { tool.openLab(nil) }.buttonStyle(.link)
            }
        }
    }

    // MARK: Markdown

    var markdownCard: some View {
        Card(L("Markdown"), symbol: "text.document") {
            Stepper(Lf(L("Base font size: %.0f pt"), tool.settings.markdown.baseFontSize), value: md(\.baseFontSize), in: 9...32)
            Stepper(tool.settings.markdown.contentWidth == 0 ? L("Text width: built in (860 pt)") : Lf(L("Text width: %d pt"), tool.settings.markdown.contentWidth),
                    value: md(\.contentWidth), in: 0...2000, step: 40)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), alignment: .leading)], alignment: .leading, spacing: 6) {
                Toggle(L("Smart quotes and dashes"), isOn: md(\.smartPunctuation))
                Toggle(L("Footnotes"), isOn: md(\.footnotes))
                Toggle(L("Line breaks start new lines"), isOn: md(\.hardBreaks))
                Toggle(L("Line breaks become spaces"), isOn: md(\.noSoftBreaks))
                Toggle(L("Table of contents"), isOn: md(\.tableOfContents))
                Toggle(L("Links for web and e-mail addresses"), isOn: md(\.autolinks))
                Toggle(L("Definition lists"), isOn: md(\.definitionLists))
                Toggle(L("GitHub alerts ([!NOTE]…)"), isOn: md(\.alerts))
                Toggle(L("MkDocs admonitions (!!!)"), isOn: md(\.admonitions))
                Toggle(L("@mentions link to GitHub"), isOn: md(\.mentions))
                Toggle(L("#hashtags"), isOn: md(\.hashtags))
                Toggle(L("Heading anchors"), isOn: md(\.headingAnchors))
                Toggle(L("==Highlight=="), isOn: md(\.highlight))
                Toggle(L("Math ($…$ and $$…$$)"), isOn: md(\.math))
                Toggle(L("Tables"), isOn: md(\.tables))
                Toggle(L("Task lists"), isOn: md(\.taskLists))
                Toggle(L("Wiki links [[Page]]"), isOn: md(\.wikiLinks))
                Toggle(L("Sub- and superscript"), isOn: md(\.subSuperscript))
                Toggle(L("Show as source"), isOn: md(\.showSource))
            }.toggleStyle(.checkbox)
            Picker(L("Strikethrough"), selection: md(\.strikethrough)) { ForEach(StrikeMode.allCases, id: \.self) { Text($0.title).tag($0) } }
            if tool.settings.markdown.tildeConflict {
                warning(L("Single-tilde strikethrough and ~subscript~ use the same mark: subscript wins, and the preview says so."))
            }
            Picker(L("Emoji shortcodes (:smile:)"), selection: md(\.emoji)) { ForEach(EmojiMode.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("YAML front matter"), selection: md(\.frontMatter)) { ForEach(FrontMatterMode.allCases, id: \.self) { Text($0.title).tag($0) } }
            Toggle(L("Front matter as a table (otherwise as code)"), isOn: md(\.frontMatterAsTable)).disabled(tool.settings.markdown.frontMatter == .off).padding(.leading, 18)
            Divider()
            Text(L("Code blocks")).font(.subheadline.bold())
            Toggle(L("Colours"), isOn: md(\.codeColours))
            Toggle(L("Line numbers"), isOn: md(\.codeLineNumbers))
            Picker(L("Tabs"), selection: md(\.codeTabWidth)) {
                Text(L("Keep tabs")).tag(0)
                ForEach([2, 4, 8], id: \.self) { Text(Lf(L("%d spaces"), $0)).tag($0) }
            }
            Picker(L("Wrap"), selection: md(\.codeWrapColumn)) {
                Text(L("Off (scroll sideways)")).tag(0)
                Text(L("At column 80")).tag(80)
                Text(L("At column 120")).tag(120)
                if ![0, 80, 120].contains(tool.settings.markdown.codeWrapColumn) { Text(Lf(L("At column %d"), tool.settings.markdown.codeWrapColumn)).tag(tool.settings.markdown.codeWrapColumn) }
            }
            Divider()
            Toggle(L("Show pictures from the document's folder"), isOn: md(\.localImages))
            note(L("Only pictures in the document's folder and the folders inside it. Pictures from the web are never loaded; a line says which were left out."))
            Toggle(L("Allow raw HTML (less safe)"), isOn: md(\.rawHTML))
            Toggle(L("Remove dangerous tags (script, iframe, style…)"), isOn: md(\.tagFilter)).disabled(!tool.settings.markdown.rawHTML).padding(.leading, 18)
            note(L("Scripts never run in previews, with or without raw HTML."))
            Picker(L("Your CSS"), selection: md(\.cssMode)) { ForEach(CSSMode.allCases, id: \.self) { Text($0.title).tag($0) } }
            TextEditor(text: md(\.customCSS)).font(.system(size: 11, design: .monospaced)).frame(height: 70)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.3)))
                .accessibilityLabel(L("CSS for Markdown previews"))
            note(L("Addresses in CSS (url(…)) are removed: previews load nothing from outside."))
        }
    }

    // MARK: Pictures and 3D

    var picturesCard: some View {
        Card(L("Pictures and 3D"), symbol: "cube") {
            Picker(L("Behind transparent pictures"), selection: set(\.background)) { ForEach(ImageBackground.allCases, id: \.self) { Text($0.title).tag($0) } }
            if tool.settings.background == .solid {
                ColorPicker(L("Colour"), selection: colorBinding(\.backgroundColor), supportsOpacity: false).padding(.leading, 18)
            }
            if tool.settings.background == .checker {
                Picker(L("Shade"), selection: set(\.checkerShade)) { ForEach(CheckerShade.allCases, id: \.self) { Text($0.title).tag($0) } }.padding(.leading, 18)
            }
            ColorPicker(L("3D model colour (previews and thumbnails)"), selection: colorBinding(\.modelColor), supportsOpacity: false)
            note(L("SVG drawings are shown at their own size, made smaller to fit but never larger. Drawings with scripts or outside content show a line saying what was left out."))
        }
    }

    func colorBinding(_ kp: WritableKeyPath<PreviewSettings, String>) -> Binding<Color> {
        Binding(get: { PreviewColor.parse(tool.settings[keyPath: kp]).map { Color(red: $0.r, green: $0.g, blue: $0.b) } ?? .white },
                set: { c in
                    guard let rgb = NSColor(c).usingColorSpace(.sRGB) else { return }
                    let hex = PreviewColor.string(Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent))
                    tool.update { $0[keyPath: kp] = hex }
                })
    }

    // MARK: Name rules

    var rulesCard: some View {
        Card(L("Languages for file names"), symbol: "text.magnifyingglass") {
            note(L("Checked before the extension. Use * and ? (e.g. *.conf, Jenkinsfile*), or a regular expression."))
            ForEach(tool.settings.nameRules) { r in ruleRow(r) }
            Button(L("Add Rule")) { tool.update { $0.nameRules.append(NameRule()) } }
        }
    }

    func ruleRow(_ r: NameRule) -> some View {
        func bind<T>(_ kp: WritableKeyPath<NameRule, T>) -> Binding<T> {
            Binding(get: { tool.settings.nameRules.first { $0.id == r.id }?[keyPath: kp] ?? r[keyPath: kp] },
                    set: { v in tool.update { s in if let i = s.nameRules.firstIndex(where: { $0.id == r.id }) { s.nameRules[i][keyPath: kp] = v } } })
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField(L("Pattern"), text: bind(\.pattern), prompt: Text("*.conf")).frame(minWidth: 120)
                Picker(L("Language"), selection: bind(\.language)) { ForEach(SyntaxLanguages.pickable, id: \.id) { Text($0.name).tag($0.id) } }
                    .labelsHidden().frame(maxWidth: 170)
                Button { tool.update { $0.nameRules.removeAll { $0.id == r.id } } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).accessibilityLabel(L("Remove rule"))
            }
            HStack {
                Toggle(L("Regular expression"), isOn: bind(\.regex)).toggleStyle(.checkbox)
                Toggle(L("Match case"), isOn: bind(\.caseSensitive)).toggleStyle(.checkbox)
                if !r.isValid { Text(L("This regular expression isn't valid.")).font(.caption).foregroundStyle(.red) }
            }.font(.callout)
        }
    }

    // MARK: Per-format settings

    var overridesCard: some View {
        Card(L("Per-format settings"), symbol: "slider.horizontal.3") {
            note(L("Settings here win over the ones above for one language or format."))
            ForEach(tool.settings.overrides.keys.sorted(), id: \.self) { key in overrideRow(key) }
            HStack {
                Picker(L("Add settings for"), selection: $newOverride) {
                    Text(L("Choose…")).tag("")
                    ForEach(overrideChoices, id: \.0) { Text($0.1).tag($0.0) }
                }.frame(maxWidth: 320)
                Button(L("Add")) { let k = newOverride; tool.update { $0.overrides[k] = FormatOverride() }; newOverride = "" }.disabled(newOverride.isEmpty)
            }
            Divider()
            Text(L("CSS for every preview")).font(.subheadline.bold())
            TextEditor(text: set(\.customCSS)).font(.system(size: 11, design: .monospaced)).frame(height: 60)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.3)))
                .accessibilityLabel(L("CSS for every preview"))
        }
    }

    var overrideChoices: [(String, String)] {
        let formats = PreviewFormats.all.filter { !["code", "textbundle"].contains($0.id) }.map { ($0.id, $0.title) }
        let langs = SyntaxLanguages.pickable.map { ($0.id, $0.name) }
        return (formats + langs).filter { tool.settings.overrides[$0.0] == nil }
    }

    func overrideTitle(_ key: String) -> String {
        PreviewFormats.format(key)?.title ?? SyntaxLanguages.language(key)?.name ?? key
    }

    func overrideRow(_ key: String) -> some View {
        func bind<T>(_ kp: WritableKeyPath<FormatOverride, T>) -> Binding<T> {
            Binding(get: { tool.settings.override(key)[keyPath: kp] }, set: { v in tool.update { s in var o = s.override(key); o[keyPath: kp] = v; s.overrides[key] = o } })
        }
        let isFormat = PreviewFormats.format(key) != nil
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                if isFormat && PreviewFormats.format(key)?.family == .code {
                    Picker(L("Colours as"), selection: bind(\.language)) {
                        Text(L("Detected")).tag("")
                        ForEach(SyntaxLanguages.pickable, id: \.id) { Text($0.name).tag($0.id) }
                    }
                }
                Picker(L("Light scheme"), selection: bind(\.themeLight)) {
                    Text(L("Same as all code")).tag("")
                    ForEach(tool.settings.allThemes.filter { !$0.dark }) { Text($0.name).tag($0.id) }
                }
                Picker(L("Dark scheme"), selection: bind(\.themeDark)) {
                    Text(L("Same as all code")).tag("")
                    ForEach(tool.settings.allThemes.filter(\.dark)) { Text($0.name).tag($0.id) }
                }
                Picker(L("Wrap"), selection: bind(\.wrap)) {
                    Text(L("Same as all code")).tag(WrapMode?.none)
                    ForEach(WrapMode.allCases, id: \.self) { Text($0.title).tag(WrapMode?.some($0)) }
                }
                Picker(L("Line numbers"), selection: bind(\.lineNumbers)) {
                    Text(L("Same as all code")).tag(LineNumbers?.none)
                    ForEach(LineNumbers.allCases, id: \.self) { Text($0.title).tag(LineNumbers?.some($0)) }
                }
                Picker(L("Font size"), selection: bind(\.fontSize)) {
                    Text(L("Same as all code")).tag(Double?.none)
                    ForEach([10.0, 11, 12, 13, 14, 16, 18, 20], id: \.self) { Text(Lf(L("%.0f pt"), $0)).tag(Double?.some($0)) }
                }
                TextField(L("CSS"), text: bind(\.css), prompt: Text(".l { }"))
                Button(L("Remove These Settings")) { tool.update { $0.overrides[key] = nil } }
            }.padding(.top, 4)
        } label: {
            Text(overrideTitle(key)).font(.callout)
        }
    }

    // MARK: Advanced

    var advancedCard: some View {
        Card(L("Window size and troubleshooting"), symbol: "gearshape.2") {
            Toggle(L("Choose the Quick Look window size automatically"), isOn: Binding(get: { tool.settings.preferredSize.automatic }, set: { v in tool.update { $0.preferredSize.automatic = v } }))
            if !tool.settings.preferredSize.automatic {
                HStack {
                    Stepper(Lf(L("Width: %d pt"), tool.settings.preferredSize.width),
                            value: Binding(get: { tool.settings.preferredSize.width }, set: { v in tool.update { $0.preferredSize.width = v } }), in: 320...4000, step: 40)
                    Stepper(Lf(L("Height: %d pt"), tool.settings.preferredSize.height),
                            value: Binding(get: { tool.settings.preferredSize.height }, set: { v in tool.update { $0.preferredSize.height = v } }), in: 240...3000, step: 40)
                }.padding(.leading, 18)
            }
            note(L("Never larger than the screen. macOS may still change the size when you resize the Quick Look window."))
            Toggle(L("Footer with file details"), isOn: set(\.footer))
            Toggle(L("Debug mode: details in the preview, and the last preview saved for bug reports"), isOn: set(\.debug))
            HStack {
                Button(L("Show Support Folder")) { try? FileManager.default.createDirectory(at: tool.folder, withIntermediateDirectories: true); System.open(tool.folder) }
                Button(L("Show Settings File")) { tool.writeExtensionSettings(); System.reveal(tool.settingsFileURL) }
                Button(L("Open Log")) { System.open(tool.logURL) }.disabled(!FileManager.default.fileExists(atPath: tool.logURL.path))
            }
        }
    }

    var thumbnailsCard: some View {
        Card(L("Thumbnails"), symbol: "photo.on.rectangle") {
            note(L("If Finder keeps showing old icons after you change thumbnail settings, reset the thumbnail cache. Relaunching Finder redraws them at once."))
            HStack {
                Button(L("Reset Thumbnails")) { tool.resetThumbnails(relaunchFinder: false) }
                Button(L("Reset and Relaunch Finder…")) { tool.resetThumbnails(relaunchFinder: true) }
            }
        }
    }
}
