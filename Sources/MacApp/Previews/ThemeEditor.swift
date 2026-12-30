import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// Colour schemes for code previews: the built-in ones can only be duplicated; your own can be edited, renamed,
/// exported, imported and deleted (with Undo).
final class ThemeEditorModel: ObservableObject {
    unowned let tool: PreviewsTool
    @Published var selected: String
    @Published var message = ""
    @Published var filter: Filter = .all
    /// The last deleted scheme and the settings before it, for Undo.
    @Published private(set) var undo: (name: String, settings: PreviewSettings)?

    enum Filter: String, CaseIterable {
        case all, light, dark, mine
        var title: String {
            switch self { case .all: return L("All"); case .light: return L("Light"); case .dark: return L("Dark"); case .mine: return L("Yours") }
        }
    }

    init(tool: PreviewsTool, select: String) { self.tool = tool; self.selected = select }

    var themes: [CodeTheme] {
        tool.settings.allThemes.filter {
            switch filter { case .all: return true; case .light: return !$0.dark; case .dark: return $0.dark; case .mine: return !$0.builtIn }
        }
    }
    var current: CodeTheme? { tool.settings.allThemes.first { $0.id == selected } }

    func uses(_ t: CodeTheme) -> [String] { tool.settings.usesOfTheme(t.id) }

    @discardableResult
    func duplicate() -> CodeTheme? {
        guard var t = current else { return nil }
        t.id = tool.settings.newThemeID(from: t.id.components(separatedBy: "-").first ?? t.id)
        t.name = Lf(L("%@ copy"), t.name)
        t.builtIn = false
        t.note = ""
        tool.update { $0.userThemes.append(t) }
        selected = t.id
        message = Lf(L("Made “%@”. Change its colours on the right."), t.name)
        return t
    }

    func edit(_ f: (inout CodeTheme) -> Void) {
        guard let i = tool.settings.userThemes.firstIndex(where: { $0.id == selected }) else { return }
        tool.update { f(&$0.userThemes[i]) }
    }

    func delete() {
        guard let t = current, !t.builtIn else { return }
        let uses = uses(t)
        let text = uses.isEmpty ? L("No setting uses it.")
            : Lf(L("It is used by: %@. Those settings go back to Paper (light) or Ink (dark)."), uses.joined(separator: ", "))
        guard System.ask("previews.delete-theme", title: Lf(L("Delete “%@”?"), t.name), text: text + " " + L("You can undo this until you close the window."),
                         buttons: [L("Delete"), L("Cancel")]) == 0 else { return }
        undo = (t.name, tool.settings)
        tool.update { $0.deleteTheme(t.id) }
        selected = tool.settings.themeLight
        message = Lf(L("Deleted “%@”."), t.name)
    }

    func undoDelete() {
        guard let u = undo else { return }
        tool.save(u.settings)
        message = Lf(L("“%@” is back."), u.name)
        undo = nil
    }

    func importTheme() {
        guard let url = System.chooseFiles(title: L("Choose a colour scheme file"), types: [.json], folders: false).first else { return }
        guard let data = try? Data(contentsOf: url) else { message = Lf(L("Error loading file “%@”."), url.lastPathComponent); return }
        guard var t = CodeTheme.imported(data) else {
            message = Lf(L("“%@” isn't a colour scheme file (it needs an id, a name and background and text colours)."), url.lastPathComponent)
            return
        }
        if let existing = tool.settings.userThemes.firstIndex(where: { $0.name == t.name }) {
            let a = System.ask("previews.import-theme", title: Lf(L("You already have “%@”."), t.name),
                               text: L("Replace your scheme with the imported one, or keep both?"), buttons: [L("Keep Both"), L("Replace"), L("Cancel")])
            if a == 2 { return }
            if a == 1 {
                t.id = tool.settings.userThemes[existing].id
                undo = (t.name, tool.settings)
                tool.update { $0.userThemes[existing] = t }
                selected = t.id
                message = Lf(L("Replaced “%@”."), t.name)
                return
            }
            t.name = Lf(L("%@ (imported)"), t.name)
        }
        if tool.settings.allThemes.contains(where: { $0.id == t.id }) { t.id = tool.settings.newThemeID(from: t.id) }
        tool.update { $0.userThemes.append(t) }
        selected = t.id
        message = Lf(L("Imported “%@”."), t.name)
    }

    func export() {
        guard let t = current else { return }
        guard let url = System.chooseSaveURL(name: t.name + ".json", type: .json) else { return }
        if System.selfTest && !System.isScratch(url) { System.record("write \(url.lastPathComponent)"); return }
        do { try t.exported().write(to: url, options: .atomic); message = Lf(L("Exported “%@”."), t.name) }
        catch { message = Lf(L("Unable to export “%@”: %@"), t.name, error.localizedDescription) }
    }
}

struct ThemeEditorView: View {
    @ObservedObject var model: ThemeEditorModel
    @ObservedObject var tool: PreviewsTool

    init(model: ThemeEditorModel) { self.model = model; self.tool = model.tool }

    var body: some View {
        HSplitView {
            list.frame(minWidth: 200, idealWidth: 240, maxWidth: 320)
            detail.frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L("Show"), selection: $model.filter) { ForEach(ThemeEditorModel.Filter.allCases, id: \.self) { Text($0.title).tag($0) } }
                .labelsHidden().pickerStyle(.segmented)
            List(selection: Binding(get: { model.selected }, set: { if let v = $0 { model.selected = v } })) {
                ForEach(model.themes) { t in
                    HStack(spacing: 8) {
                        swatch(t)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.name)
                            let u = model.uses(t)
                            Text(u.isEmpty ? (t.builtIn ? L("Built in") : L("Yours")) : u.count == 1 ? L("Used by 1 setting") : Lf(L("Used by %d settings"), u.count))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.tag(t.id)
                }
            }
            HStack {
                Button(L("Duplicate")) { model.duplicate() }.disabled(model.current == nil)
                Button(L("Delete…")) { model.delete() }.disabled(model.current?.builtIn ?? true)
                Spacer()
            }
            HStack {
                Button(L("Import…")) { model.importTheme() }
                Button(L("Export…")) { model.export() }.disabled(model.current == nil)
                Spacer()
            }
        }.padding(10)
    }

    func swatch(_ t: CodeTheme) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(color(t.background)).frame(width: 28, height: 20)
            .overlay(Text("Aa").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(color(t.style(.keyword)?.color ?? t.foreground)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.15)))
            .accessibilityHidden(true)
    }

    func color(_ hex: String) -> Color {
        guard let c = PreviewColor.parse(hex) else { return .clear }
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    func hexBinding(_ get: @escaping (CodeTheme) -> String, _ set: @escaping (inout CodeTheme, String) -> Void) -> Binding<Color> {
        Binding(get: { model.current.map { color(get($0)) } ?? .clear },
                set: { c in
                    guard let rgb = NSColor(c).usingColorSpace(.sRGB) else { return }
                    let hex = PreviewColor.string(Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent))
                    model.edit { set(&$0, hex) }
                })
    }

    @ViewBuilder var detail: some View {
        if let t = model.current {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let u = model.undo {
                        HStack {
                            Text(Lf(L("Deleted “%@”."), u.name)).font(.callout)
                            Spacer()
                            Button(L("Undo")) { model.undoDelete() }
                        }.padding(8).background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.1)))
                    }
                    if !model.message.isEmpty { Text(model.message).font(.callout).fixedSize(horizontal: false, vertical: true) }
                    if t.builtIn {
                        Text(L("Built-in schemes can't be changed. Duplicate one to make your own.")).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Group {
                        TextField(L("Name"), text: Binding(get: { t.name }, set: { v in model.edit { $0.name = v } }))
                        Toggle(L("Dark scheme"), isOn: Binding(get: { t.dark }, set: { v in model.edit { $0.dark = v } }))
                        colorRow(L("Background"), hexBinding({ $0.background }, { $0.background = $1 }))
                        colorRow(L("Text"), hexBinding({ $0.foreground }, { $0.foreground = $1 }))
                        colorRow(L("Line numbers"), hexBinding({ $0.lineNumber }, { $0.lineNumber = $1 }))
                        Divider()
                        ForEach(TokenKind.allCases, id: \.self) { k in tokenRow(t, k) }
                    }.disabled(t.builtIn)
                    sample(t)
                }.padding(14)
            }
        } else {
            Text(L("Choose a scheme.")).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    func tokenRow(_ t: CodeTheme, _ k: TokenKind) -> some View {
        let s = t.style(k)
        func setStyle(_ f: @escaping (inout TokenStyle) -> Void) {
            model.edit { th in var st = th.styles[k.rawValue] ?? TokenStyle(th.foreground); f(&st); th.styles[k.rawValue] = st }
        }
        return HStack(spacing: 6) {
            Text(k.title).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            ColorPicker(k.title, selection: hexBinding({ $0.style(k)?.color ?? $0.foreground }, { th, hex in
                var st = th.styles[k.rawValue] ?? TokenStyle(th.foreground); st.color = hex; th.styles[k.rawValue] = st
            }), supportsOpacity: false).labelsHidden()
            Toggle(isOn: Binding(get: { s?.bold ?? false }, set: { v in setStyle { $0.bold = v } })) { Text("B").bold() }
                .toggleStyle(.button).help(L("Bold")).accessibilityLabel(Lf(L("%@ bold"), k.title))
            Toggle(isOn: Binding(get: { s?.italic ?? false }, set: { v in setStyle { $0.italic = v } })) { Text("I").italic() }
                .toggleStyle(.button).help(L("Italic")).accessibilityLabel(Lf(L("%@ italic"), k.title))
            Toggle(isOn: Binding(get: { s?.underline ?? false }, set: { v in setStyle { $0.underline = v } })) { Text("U").underline() }
                .toggleStyle(.button).help(L("Underline")).accessibilityLabel(Lf(L("%@ underlined"), k.title))
        }.font(.callout)
    }

    func colorRow(_ title: String, _ b: Binding<Color>) -> some View {
        HStack {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            ColorPicker(title, selection: b, supportsOpacity: false).labelsHidden()
        }.font(.callout)
    }

    /// A few coloured words in the scheme (drawn natively, so the editor doesn't need a web view).
    func sample(_ t: CodeTheme) -> some View {
        func part(_ s: String, _ k: TokenKind?) -> Text {
            let st = k.flatMap { t.style($0) }
            var x = Text(s).foregroundColor(color(st?.color ?? t.foreground))
            if st?.bold == true { x = x.bold() }
            if st?.italic == true { x = x.italic() }
            if st?.underline == true { x = x.underline() }
            return x
        }
        let line1 = part("let ", .keyword) + part("count", .variable) + part(": ", nil) + part("Int", .type) + part(" = ", .operatorSign) + part("42", .number)
        let line2 = part("print", .function) + part("(", nil) + part("\"done\"", .string) + part(") ", nil) + part("// finished", .comment)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) { Text("1").foregroundColor(color(t.lineNumber)); line1 }
            HStack(spacing: 10) { Text("2").foregroundColor(color(t.lineNumber)); line2 }
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(color(t.background)))
        .accessibilityElement(children: .combine)
    }
}
