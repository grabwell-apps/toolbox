import AppKit
import SwiftUI
import ToolboxCore

/// The filter library and rule editor: saved filters on the left (New, Remove or Restore), the chosen filter's
/// rules on the right. Changes are kept only when Save is pressed.
final class FilterEditorModel: ObservableObject {
    let tool: DiskTool
    @Published var selectedID: String?
    @Published var draft: SpaceFilter?
    @Published var message = ""
    init(tool: DiskTool) { self.tool = tool }

    var library: SpaceFilterLibrary { tool.settings.space.filters }
    var isDirty: Bool { draft != nil && draft != selectedID.flatMap { library.filter($0) } }

    func choose(_ id: String?) {
        if isDirty, System.ask("disk.filter-discard", title: L("Discard changes to this filter?"), text: L("The rules you changed aren't saved yet."),
                               buttons: [L("Discard"), L("Cancel")]) != 0 { return }
        selectedID = id
        draft = id.flatMap { library.filter($0) }
        message = ""
    }

    func newFilter() {
        var f = SpaceFilter(name: L("New Filter"), rules: [SpaceRule(what: .folderName, test: .equals, value: "node_modules")])
        f.combine = .any
        tool.update { $0.space.filters.save(f) }
        selectedID = f.id; draft = f
        message = L("New filter added. Change its rules, then Save.")
    }

    func save() {
        guard var f = draft else { return }
        f.name = f.name.trimmingCharacters(in: .whitespaces)
        if f.name.isEmpty { message = L("Give the filter a name."); return }
        if let p = f.problems.first { message = p; return }
        tool.update { $0.space.filters.save(f) }
        draft = f
        message = L("Saved.")
    }

    /// Removes a user filter, or restores a shipped one to how it came.
    func remove() {
        guard let id = selectedID else { return }
        let shipped = SpaceFilter.shipped.contains { $0.id == id }
        let a = System.ask("disk.filter-remove", title: shipped ? L("Restore this filter?") : L("Remove this filter?"),
                           text: shipped ? L("It goes back to the rules it came with.") : L("Windows using it show everything again."),
                           buttons: [shipped ? L("Restore") : L("Remove"), L("Cancel")])
        guard a == 0 else { return }
        var restored = false
        tool.update { restored = $0.space.filters.remove(id) }
        if restored { draft = library.filter(id); message = L("Restored.") }
        else { selectedID = nil; draft = nil; message = L("Removed.") }
    }

    func addRule() { draft?.rules.append(SpaceRule(what: .name, test: .contains, value: "")) }
    func removeRule(_ id: String) { draft?.rules.removeAll { $0.id == id } }
}

struct SpaceFilterEditor: View {
    @ObservedObject var model: FilterEditorModel
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: Binding(get: { model.selectedID }, set: { model.choose($0) })) {
                    ForEach(model.library.all, id: \.id) { f in
                        HStack {
                            Text(f.name).lineLimit(1)
                            Spacer()
                            if model.library.isEdited(f.id) { Text(L("edited")).font(.caption2).foregroundStyle(.secondary) }
                            else if f.builtIn { Image(systemName: "lock").font(.caption2).foregroundStyle(.secondary).help(L("Shipped with the app")) }
                        }.tag(Optional(f.id))
                    }
                }
                Divider()
                HStack(spacing: 6) {
                    Button { model.newFilter() } label: { Image(systemName: "plus") }.help(L("New Filter")).accessibilityLabel(L("New Filter"))
                    Button { model.remove() } label: { Image(systemName: "minus") }
                        .disabled(model.selectedID == nil || (SpaceFilter.shipped.contains { $0.id == model.selectedID } && !model.library.isEdited(model.selectedID ?? "")))
                        .help(L("Remove, or restore a shipped filter")).accessibilityLabel(L("Remove"))
                    Spacer()
                }.buttonStyle(.borderless).padding(6)
            }
            .frame(width: 200)
            Divider()
            editor.frame(minWidth: 459, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 660, idealWidth: 820, minHeight: 360, idealHeight: 480)
    }

    @ViewBuilder var editor: some View {
        if let d = model.draft {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField(L("Name"), text: Binding(get: { d.name }, set: { model.draft?.name = $0 })).textFieldStyle(.roundedBorder)
                    Picker("", selection: Binding(get: { d.combine }, set: { model.draft?.combine = $0 })) {
                        ForEach(SpaceFilter.Combine.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().frame(width: 240)
                }
                Toggle(L("Hide folders left empty by the filter"), isOn: Binding(get: { d.hideEmptyFolders }, set: { model.draft?.hideEmptyFolders = $0 }))
                Text(L("Rules that exclude leave matching items out; rules that include keep only matching files. Folder-name rules always exclude, and when this filter is chosen before a scan those folders aren't read at all."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(d.rules) { r in RuleRow(model: model, rule: r) }
                        if d.rules.isEmpty { Text(L("No rules: the filter keeps everything.")).foregroundStyle(.secondary).padding(8) }
                    }
                }
                HStack {
                    Button(L("Add Rule")) { model.addRule() }
                    Text(model.message).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    Button(L("Revert")) { model.draft = model.library.filter(d.id) }.disabled(!model.isDirty)
                    Button(L("Save")) { model.save() }.keyboardShortcut(.defaultAction).disabled(!model.isDirty)
                }
            }
            .padding(12)
        } else {
            VStack(spacing: 8) {
                Text(L("Choose a filter, or press + to make one.")).foregroundStyle(.secondary)
                if !model.message.isEmpty { Text(model.message).font(.callout) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct RuleRow: View {
    @ObservedObject var model: FilterEditorModel
    let rule: SpaceRule
    func bind<T>(_ kp: WritableKeyPath<SpaceRule, T>) -> Binding<T> {
        Binding(get: { model.draft?.rules.first { $0.id == rule.id }?[keyPath: kp] ?? rule[keyPath: kp] },
                set: { v in if let i = model.draft?.rules.firstIndex(where: { $0.id == rule.id }) { model.draft?.rules[i][keyPath: kp] = v } })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Toggle("", isOn: bind(\.enabled)).labelsHidden().help(L("Use this rule"))
                Picker("", selection: bind(\.include)) { Text(L("Exclude")).tag(false); Text(L("Include")).tag(true) }.labelsHidden().frame(width: 96)
                Picker("", selection: Binding(get: { rule.what }, set: { w in
                    if let i = model.draft?.rules.firstIndex(where: { $0.id == rule.id }) {
                        model.draft?.rules[i].what = w
                        if !w.tests.contains(model.draft!.rules[i].test) { model.draft?.rules[i].test = w.tests[0] }
                    }
                })) { ForEach(SpaceRule.What.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().frame(minWidth: 120, maxWidth: 170)
                Picker("", selection: bind(\.test)) { ForEach(rule.what.tests, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().frame(minWidth: 130, maxWidth: 200)
                Spacer(minLength: 0)
                Button { model.removeRule(rule.id) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).accessibilityLabel(L("Remove Rule"))
            }
            if rule.test != .isTrue { HStack(spacing: 6) { valueField }.padding(.leading, 28).padding(.trailing, 24) }
            if let p = rule.problem, rule.enabled { Text(p).font(.caption).foregroundStyle(.orange).padding(.leading, 28) }
        }
    }
    @ViewBuilder var valueField: some View {
        switch rule.test {
        case .isTrue: EmptyView()
        case .isKind:
            Picker("", selection: bind(\.value)) { ForEach(FileKind.allCases, id: \.self) { Text($0.title).tag($0.rawValue) } }.labelsHidden()
        case .between:
            TextField("YYYY-MM-DD", text: bind(\.value)).textFieldStyle(.roundedBorder)
            TextField("YYYY-MM-DD", text: bind(\.value2)).textFieldStyle(.roundedBorder)
        default:
            TextField(rule.what == .size ? L("e.g. 10 MB") : rule.what == .modified ? "YYYY-MM-DD" : L("Text"), text: bind(\.value)).textFieldStyle(.roundedBorder)
        }
    }
}
