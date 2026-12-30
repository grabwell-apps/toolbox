import AppKit
import SwiftUI
import ToolboxCore

/// The layout editor: pick a display, then a template or one of your layouts for it; edit templates' settings,
/// make, edit, duplicate and delete your own layouts, and draw their zones.
final class LayoutEditorController: ObservableObject {
    unowned let tool: ZonesTool
    init(tool: ZonesTool) { self.tool = tool }

    @Published var targetKey: String?
    @Published var dialog: EditorDialog?
    /// The zone editor that is open (grid or canvas), if any.
    private(set) var zoneEditor: ZoneEditorSession?
    static let windowName = "zones-editor"

    var isOpen: Bool {
        guard let w = tool.controller?.windows.windows[LayoutEditorController.windowName] else { return false }
        return w.isVisible || (System.selfTest && openInTest)
    }
    private var openInTest = false

    var target: DisplayInfo? { tool.displays.first { $0.key == targetKey } ?? tool.displays.first }

    /// The shortcut, the Settings button and the command line all toggle: an open editor closes.
    func toggle() { if isOpen || zoneEditor != nil { close() } else { open() } }

    func open() {
        tool.refreshDisplays()
        let pick: DisplayInfo? = {
            if tool.settings.editorOpensOn == .focusedWindow, let w = System.focusedWindow(), let d = tool.display(of: w) { return d }
            return tool.pointerDisplay
        }()
        targetKey = pick?.key
        dialog = nil
        guard let c = tool.controller else { return }
        let w = c.windows.show(LayoutEditorController.windowName, title: L("Zone Layouts"), size: CGSize(width: 820, height: 700), min: CGSize(width: 360, height: 420)) {
            LayoutEditorView(editor: self, tool: self.tool)
        }
        openInTest = true
        // Sized to fit the target display and centred on it.
        if let d = pick, !System.selfTest {
            let screen = System.appKitRect(d.visibleFrame)
            var f = w.frame
            f.size.width = min(f.width, screen.width - 40); f.size.height = min(f.height, screen.height - 40)
            f.origin = CGPoint(x: screen.midX - f.width / 2, y: screen.midY - f.height / 2)
            w.setFrame(f, display: true)
        }
    }

    func close() {
        zoneEditor?.cancel()
        zoneEditor = nil
        endPreview()
        dialog = nil
        openInTest = false
        tool.controller?.windows.close(LayoutEditorController.windowName)
    }

    // MARK: Preview and apply

    func preview(_ id: String) {
        guard let d = target, let l = tool.library.layout(id) else { return }
        tool.overlays.show(display: d, zones: ZoneMath.rects(l, in: tool.area(for: d)), highlighted: [], target: nil, settings: tool.settings, fade: false)
    }

    func endPreview() { tool.overlays.hideAll() }

    func apply(_ id: String, andClose: Bool = false) {
        guard let d = target else { return }
        tool.changeLibrary { $0.apply(id, to: tool.displayKey(d)) }
        tool.model.log.log("Zones: \(id) applied to \(d.name)")
        if andClose { close() }
    }

    func isApplied(_ id: String) -> Bool {
        guard let d = target else { return false }
        return tool.library.layoutID(for: d, spanning: tool.spanning) == id
    }

    // MARK: Changing layouts

    func create(name: String, type: LayoutType) {
        var made: ZoneLayout?
        tool.changeLibrary { made = $0.create(name: name, type: type) }
        dialog = nil
        if let made { editZones(made.id, isNew: true) }
    }

    func duplicate(_ id: String) {
        var copy: ZoneLayout?
        tool.changeLibrary { copy = $0.duplicate(id) }
        if let copy {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: Lf(L("%@ was created"), copy.name), .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    func delete(_ id: String) {
        guard let l = tool.library.layout(id) else { return }
        let a = System.ask("zones-delete", title: L("Are you sure you want to delete this layout?"),
                           text: Lf(L("“%@” is removed. Displays using it switch to No layout."), l.name),
                           buttons: [L("Delete"), L("Cancel")])
        guard a == 0 else { return }
        tool.changeLibrary { $0.delete(id) }
        dialog = nil
    }

    func save(_ l: ZoneLayout) {
        tool.changeLibrary { $0.update(l) }
    }

    func setDefault(_ id: String?, vertical: Bool) {
        tool.changeLibrary { if vertical { $0.verticalDefault = id } else { $0.horizontalDefault = id } }
    }

    /// Opens the grid or canvas editor on the target display; the main window hides until it closes.
    func editZones(_ id: String, isNew: Bool = false) {
        guard let l = tool.library.layout(id), l.isCustom, let d = target else { return }
        dialog = nil
        endPreview()
        tool.controller?.windows.windows[LayoutEditorController.windowName]?.orderOut(nil)
        zoneEditor = ZoneEditorSession(layout: l, display: d, area: tool.area(for: d), settings: tool.settings) { [weak self] result in
            guard let self else { return }
            self.zoneEditor = nil
            if let result {
                self.tool.changeLibrary { $0.update(result) }
                if isNew { self.apply(result.id) }
            } else if isNew {
                // A new layout left with Cancel stays as it was created (an empty canvas or three columns).
            }
            if let w = self.tool.controller?.windows.windows[LayoutEditorController.windowName] { System.showWindow(w, name: LayoutEditorController.windowName) }
        }
    }
}

enum EditorDialog: Identifiable, Equatable {
    case template(String), custom(String), newLayout
    var id: String {
        switch self { case .template(let i): return "t." + i; case .custom(let i): return "c." + i; case .newLayout: return "new" }
    }
}

/// A small drawing of a layout's zones.
struct LayoutPreview: View {
    let layout: ZoneLayout
    var highlight = false
    var body: some View {
        Canvas { ctx, size in
            let area = CGRect(origin: .zero, size: size)
            ctx.fill(Path(roundedRect: area, cornerRadius: 6), with: .color(.primary.opacity(0.05)))
            let spacing = layout.usesSpacing && layout.showSpacing ? max(2, min(6, Double(layout.spacing) / 4)) : 0
            for r in ZoneMath.rects(layout.unitZones, spacing: spacing, in: area.insetBy(dx: 2, dy: 2)) {
                let p = Path(roundedRect: r.insetBy(dx: 1, dy: 1), cornerRadius: 3)
                ctx.fill(p, with: .color(highlight ? Color.accentColor.opacity(0.35) : .primary.opacity(0.12)))
                ctx.stroke(p, with: .color(highlight ? Color.accentColor : .primary.opacity(0.35)), lineWidth: 1)
            }
        }
        .aspectRatio(16.0 / 10.0, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

struct LayoutEditorView: View {
    @ObservedObject var editor: LayoutEditorController
    @ObservedObject var tool: ZonesTool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if tool.displays.count > 1 && !tool.spanning { displayStrip }
                if tool.spanning { Label(L("Zones span all displays: this layout covers them as one area."), systemImage: "rectangle.3.group").font(.callout) }
                Text(L("Templates")).font(.title3.bold())
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12)], alignment: .leading, spacing: 12) {
                    ForEach(tool.library.templates) { card($0) }
                }
                HStack {
                    Text(L("Custom")).font(.title3.bold())
                    Spacer()
                    Button { editor.dialog = .newLayout } label: { Label(L("Create new layout"), systemImage: "plus") }
                }
                if tool.library.custom.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "rectangle.split.3x3").font(.system(size: 36)).foregroundStyle(.secondary)
                        Text(L("Create or duplicate a layout to get started")).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity).padding(24)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12)], alignment: .leading, spacing: 12) {
                        ForEach(tool.library.custom) { card($0) }
                    }
                }
                Text(L("Hover over a layout to see it on the display, click to use it, double-click to use it and close. The Settings page has the rest: how zones look, the keys, which windows."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
        .frame(minWidth: 360, minHeight: 420)
        .sheet(item: $editor.dialog) { d in
            switch d {
            case .template(let id): if let l = tool.library.layout(id) { TemplateDialog(editor: editor, tool: tool, layout: l) }
            case .custom(let id): if let l = tool.library.layout(id) { CustomDialog(editor: editor, tool: tool, layout: l) }
            case .newLayout: NewLayoutDialog(editor: editor, name: tool.library.nextCustomName())
            }
        }
        .onDisappear { editor.endPreview() }
    }

    var displayStrip: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(spacing: 10) {
                ForEach(tool.displays, id: \.key) { d in
                    let on = editor.target?.key == d.key
                    Button { editor.targetKey = d.key } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.name).font(.headline).lineLimit(1)
                            Text(Lf(L("Display %d · %d×%d · %d%%"), d.number, d.pixelSize.w, d.pixelSize.h, d.scalePercent)).font(.caption).foregroundStyle(.secondary)
                            Text(tool.library.layout(for: d, spanning: false).displayName).font(.caption)
                        }
                        .padding(10)
                        .frame(minWidth: 160, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }.padding(.bottom, 6)
        }
    }

    func card(_ l: ZoneLayout) -> some View {
        let applied = editor.isApplied(l.id)
        return VStack(alignment: .leading, spacing: 6) {
            LayoutPreview(layout: l, highlight: applied)
            HStack {
                Text(l.displayName).lineLimit(1).font(.callout.weight(applied ? .semibold : .regular))
                if let k = l.quickKey { Badge(text: "⌃⌥⌘\(k)") }
                Spacer()
                if !l.isBlank {
                    Button { editor.dialog = l.isCustom ? .custom(l.id) : .template(l.id) } label: { Image(systemName: "pencil") }
                        .buttonStyle(.borderless).help(L("Edit")).accessibilityLabel(Lf(L("Edit %@"), l.displayName))
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(applied ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: applied ? 2 : 1))
        .contentShape(Rectangle())
        .onHover { inside in if inside { editor.preview(l.id) } else { editor.endPreview() } }
        .onTapGesture(count: 2) { editor.apply(l.id, andClose: true) }
        .onTapGesture { editor.apply(l.id) }
        .contextMenu {
            if !l.isBlank {
                Button(L("Edit")) { editor.dialog = l.isCustom ? .custom(l.id) : .template(l.id) }
                if l.isCustom {
                    Button(L("Edit zones")) { editor.editZones(l.id) }
                    Button(L("Duplicate")) { editor.duplicate(l.id) }
                    Divider()
                    Button(L("Delete"), role: .destructive) { editor.delete(l.id) }
                } else {
                    Button(L("Create custom layout")) { editor.duplicate(l.id) }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(l.displayName + (applied ? ", " + L("in use") : ""))
        .accessibilityAddTraits(.isButton)
    }
}

/// Settings shared by both edit dialogs: space around zones, highlight distance, orientation defaults.
struct LayoutCommonFields: View {
    @Binding var layout: ZoneLayout
    @ObservedObject var editor: LayoutEditorController
    @ObservedObject var tool: ZonesTool

    var body: some View {
        if layout.usesSpacing {
            Toggle(L("Space around zones"), isOn: $layout.showSpacing)
            NumberRow(title: L("Space size"), value: $layout.spacing, range: ZoneLayout.spacingRange, unit: L("points")).disabled(!layout.showSpacing)
        }
        NumberRow(title: L("Highlight distance"), value: $layout.highlightDistance, range: ZoneLayout.distanceRange, unit: L("points"))
        Text(L("How close to a neighbouring zone the pointer must be to span both.")).font(.caption).foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 6) {
            defaultButton(vertical: false)
            defaultButton(vertical: true)
        }
    }

    func defaultButton(vertical: Bool) -> some View {
        let isDefault = (vertical ? tool.library.verticalDefault : tool.library.horizontalDefault) == layout.id
        return Button {
            editor.setDefault(isDefault ? nil : layout.id, vertical: vertical)
        } label: {
            Label(isDefault ? (vertical ? L("Default for vertical displays") : L("Default for horizontal displays"))
                            : (vertical ? L("Set as default for vertical displays") : L("Set as default for horizontal displays")),
                  systemImage: isDefault ? "checkmark.circle.fill" : (vertical ? "rectangle.portrait" : "rectangle"))
        }
        .help(isDefault ? L("Click to clear this default") : L("Displays with no layout of their own get this one"))
    }
}

/// A whole number with a slider, − and + buttons and a box; Return in the box commits.
struct NumberRow: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var unit = ""
    var body: some View {
        HStack {
            Text(title)
            Slider(value: Binding(get: { Double(min(value, range.upperBound)) }, set: { value = Int($0.rounded()) }),
                   in: Double(range.lowerBound)...Double(min(range.upperBound, max(range.lowerBound + 1, 200))))
                .frame(minWidth: 80)
                .accessibilityValue(unit.isEmpty ? "\(value)" : "\(value) \(unit)")
            Stepper("", value: $value, in: range).labelsHidden()
            TextField("", value: $value, format: .number).frame(width: 56).multilineTextAlignment(.trailing)
                .onSubmit { value = min(max(value, range.lowerBound), range.upperBound) }
            if !unit.isEmpty { Text(unit).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

struct TemplateDialog: View {
    @ObservedObject var editor: LayoutEditorController
    @ObservedObject var tool: ZonesTool
    @State var layout: ZoneLayout
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Lf(L("Edit “%@”"), layout.displayName)).font(.title3.bold())
            LayoutPreview(layout: layout).frame(height: 120)
            NumberRow(title: L("Number of zones"), value: $layout.zoneCount, range: ZoneLayout.zoneCountRange)
            LayoutCommonFields(layout: $layout, editor: editor, tool: tool)
            HStack {
                Button(L("Create custom layout")) { editor.save(layout); editor.duplicate(layout.id); dismiss() }
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) { editor.save(layout); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 340, idealWidth: 480, maxWidth: 560)
    }
}

struct CustomDialog: View {
    @ObservedObject var editor: LayoutEditorController
    @ObservedObject var tool: ZonesTool
    @State var layout: ZoneLayout
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(Lf(L("Edit “%@”"), layout.name)).font(.title3.bold())
                Spacer()
                Button { editor.duplicate(layout.id); dismiss() } label: { Image(systemName: "plus.square.on.square") }.help(L("Duplicate")).accessibilityLabel(L("Duplicate"))
                Button { editor.delete(layout.id) } label: { Image(systemName: "trash") }.help(L("Delete")).accessibilityLabel(L("Delete"))
            }
            LayoutPreview(layout: layout).frame(height: 120)
            TextField(L("Name"), text: $layout.name)
            Picker(L("Layout shortcut"), selection: $layout.quickKey) {
                Text(L("None")).tag(Int?.none)
                ForEach(tool.library.freeQuickKeys(for: layout.id), id: \.self) { Text("\($0)").tag(Int?.some($0)) }
            }
            Text(L("Press ⌃⌥⌘ and this key to use the layout on the display under the pointer.")).font(.caption).foregroundStyle(.secondary)
            Button(L("Edit zones…")) { editor.save(layout); editor.editZones(layout.id) }
            LayoutCommonFields(layout: $layout, editor: editor, tool: tool)
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) {
                    if layout.name.trimmingCharacters(in: .whitespaces).isEmpty { layout.name = tool.library.nextCustomName() }
                    let key = layout.quickKey
                    layout.quickKey = tool.library.layout(layout.id)?.quickKey
                    editor.save(layout)
                    tool.changeLibrary { try? $0.setQuickKey(key, for: layout.id) }
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 340, idealWidth: 480, maxWidth: 560)
    }
}

struct NewLayoutDialog: View {
    @ObservedObject var editor: LayoutEditorController
    @State var name: String
    @State private var type: LayoutType = .grid
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Choose layout type")).font(.title3.bold())
            TextField(L("Name"), text: $name)
            Picker("", selection: $type) {
                VStack(alignment: .leading) { Text(L("Grid")); Text(L("Zones side by side or stacked; split and merge them.")).font(.caption).foregroundStyle(.secondary) }.tag(LayoutType.grid)
                VStack(alignment: .leading) { Text(L("Canvas")); Text(L("Free zones that may overlap.")).font(.caption).foregroundStyle(.secondary) }.tag(LayoutType.canvas)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Create")) { editor.create(name: name.trimmingCharacters(in: .whitespaces), type: type) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 320, idealWidth: 420, maxWidth: 520)
    }
}
