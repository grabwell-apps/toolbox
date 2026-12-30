import AppKit
import SwiftUI
import ToolboxCore

/// The Workspaces page below the tool's switch and part switches. The restore settings of the originals (General,
/// Ignore list, Advanced with Reset) are cards here.
struct WorkspacesSettingsPage: View {
    @ObservedObject var tool: WorkspacesTool
    @ObservedObject var model: AppModel

    func bind<T>(_ kp: WritableKeyPath<WorkspacesSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings[keyPath: kp] }, set: { v in tool.update { $0[keyPath: kp] = v } })
    }
    func command(_ id: String) -> ShortcutCommand? { tool.commands.first { $0.id == "workspaces.\(id)" } }

    /// A part switch (launch, restore) is off: its cards are greyed.
    func partOff(_ p: String) -> Bool {
        guard let part = WorkspacesTool.parts.first(where: { $0.id == p }) else { return false }
        return !ToolStates.isPartEnabled(part, of: tool.descriptor, in: model.settings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !tool.status.isEmpty {
                HStack {
                    Label(tool.status, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("Dismiss")) { tool.status = "" }.buttonStyle(.link)
                }.padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }
            workspacesCard.greyed(partOff("launch")).anchor("workspaces.editor")
            restoreCard.greyed(partOff("restore")).anchor("workspaces.restore")
            storedCard.greyed(partOff("restore")).anchor("workspaces.stored")
            ignoreCard.anchor("workspaces.ignore")
            keysCard.anchor("workspaces.keys")
            limitsCard
            advancedCard.anchor("workspaces.advanced")
        }
    }

    // MARK: Workspaces

    var workspacesCard: some View {
        Card(L("Workspaces"), symbol: "square.stack.3d.up") {
            HStack {
                Button(L("Open Editor")) { tool.editor.toggle() }
                if let c = command("editor") { ShortcutField(model: model, command: c) }
            }
            if tool.library.workspaces.isEmpty {
                Text(L("No workspaces yet. In the editor, Create Workspace records the apps that are open and where their windows are."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(tool.library.sorted(tool.library.workspaces, by: tool.settings.sort).prefix(8)) { w in
                    HStack {
                        Text(w.name)
                        Text(w.appCountText).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("Launch")) { tool.editor.launch(w.id) }.disabled(tool.isLaunching)
                    }.font(.callout)
                }
            }
            Text(Lf(L("Also from the menu bar menu, a launcher file, a link (%@://run/workspaces/launch?name=…) or the command line (run workspaces launch <name>)."), AppInfo.scheme))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(L("Every action from links and scripts…")) { tool.controller?.openHelp("workspaces-links") }.buttonStyle(.link).font(.caption)
            Stepper(Lf(L("Wait up to %d s without progress for new windows"), Int(tool.settings.windowWait)),
                    value: bind(\.windowWait), in: WorkspacesSettings.windowWaitRange, step: 1)
            Toggle(L("Close the launch window when it's done"), isOn: bind(\.closeStatusWhenDone))
        }
    }

    // MARK: Restore

    var restoreCard: some View {
        Card(L("Put windows back"), symbol: "arrow.uturn.backward.square") {
            Toggle(L("When a display is added, removed or changed"), isOn: bind(\.restoreOnDisplayChange))
            Toggle(L("After sleep and unlock (docks and displays that drop off while asleep)"), isOn: bind(\.restoreOnWake))
            Toggle(L("When an app opens (its windows go back to their places)"), isOn: bind(\.restoreOnAppLaunch))
            Toggle(Lf(L("When %@ starts"), AppInfo.name), isOn: bind(\.restoreOnStart))
            Toggle(L("Remember window positions for each display setup by itself"), isOn: bind(\.rememberAutomatically))
            Text(L("Every half minute and before sleep, only while nothing is changing. Without it, only windows you store are put back."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // Two long choices: radio buttons show them whole where a pop-up cut them off (BUG 54).
            Picker(L("Put them back"), selection: bind(\.source)) {
                ForEach(RestoreSource.allCases, id: \.self) { Text($0.title).fixedSize(horizontal: false, vertical: true).tag($0) }
            }.pickerStyle(.radioGroup)
            Text(L("“When an app opens” and display changes use these places, not your saved workspaces (launch a workspace for those)."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(L("Bring restored windows to the front"), isOn: bind(\.bringToFront))
            Toggle(L("Tell me when windows couldn't be put back"), isOn: bind(\.notifyUnplaced))
            if let r = tool.lastRestore { reportView(r) }
        }
    }

    func reportView(_ r: RestoreReport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            Text(L("Last time") + ": " + LastLaunchedText.ago(r.date) + " – " + r.summary).font(.callout)
            ForEach(r.unplaced, id: \.self) { i in
                Label("\(i.app): \(i.label) – \(i.reason)", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            if !r.notFound.isEmpty {
                DisclosureGroup(Lf(L("%d stored windows weren't open"), r.notFound.count)) {
                    ForEach(r.notFound, id: \.self) { i in Text("\(i.app): \(i.label) – \(i.reason)").font(.caption).foregroundStyle(.secondary) }
                }.font(.caption)
            }
        }
    }

    // MARK: Stored windows

    var storedCard: some View {
        Card(L("Stored window positions"), symbol: "tray.and.arrow.down") {
            if let c = tool.currentConfiguration {
                HStack {
                    Text(Lf(L("These displays: %@"), c.name)).font(.callout)
                    Spacer()
                    Picker(L("Profile"), selection: Binding(get: { c.activeProfile }, set: { v in tool.switchProfile(v) })) {
                        ForEach(c.profiles) { Text($0.name).tag($0.id) }
                    }.fixedSize()
                }
                Text(Lf(L("%d windows stored, %d remembered"), c.profile.windows.count, c.lastKnown.count)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(L("Nothing stored for these displays yet.")).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button(L("Store Window Positions")) { tool.storeWindows() }
                Button(L("Restore")) { tool.restoreStored() }.disabled(!tool.canRestore)
                Button(L("Display Setups…")) { tool.setups.open() }
            }
            Text(L("Each display setup (which displays, their resolutions and arrangement) keeps its own stored windows. Hold ⌥ in the menu bar menu to store or restore just the front app."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(L("Ask before replacing stored windows"), isOn: bind(\.askBeforeReplacing))
        }
    }

    // MARK: Ignore list

    var ignoreCard: some View {
        Card(L("Apps left alone"), symbol: "hand.raised") {
            AppListEditor(title: L("Apps whose windows are never stored, restored or arranged"), apps: bind(\.ignoredApps))
            Toggle(L("Also leave known problem apps alone"), isOn: bind(\.skipIncompatible))
            Text(IncompatibleApps.list.map(\.name).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary)
            Text(L("Desktop widgets and system parts (Dock, menu bar, Control Centre) are never moved."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Shortcuts

    var keysCard: some View {
        Card(L("Shortcuts"), symbol: "keyboard") {
            ForEach(tool.commands.filter { $0.id != "workspaces.editor" }, id: \.id) { c in
                HStack {
                    Text(c.title).font(.callout)
                    Spacer()
                    ShortcutField(model: model, command: c)
                }
            }
            Text(L("Show the menu at the pointer is in Keyboard (the app's own shortcuts)."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Limits

    var limitsCard: some View {
        Card(L("What macOS allows"), symbol: "info.circle") {
            Text(L("Only windows on the current Space can be seen and moved, so stored windows are put back Space by Space. A window saved in full screen goes back to full screen; Split View windows can't be placed."))
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            Text(L("Stage Manager groups can't be stored or restored."))
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            if System.macOSTiling.stageManager {
                Label(L("Stage Manager is on: restored windows may be regrouped by it."), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            Button(L("Desktop & Dock Settings…")) { System.openDesktopAndDock() }
        }
    }

    // MARK: Advanced

    var advancedCard: some View {
        Card(L("Advanced"), symbol: "gearshape.2") {
            Stepper(Lf(L("Wait %.1f s for displays to settle"), tool.settings.settleDelay), value: bind(\.settleDelay), in: WorkspacesSettings.settleRange, step: 0.5)
            Stepper(Lf(L("After wake, wait up to %d s for displays to come back"), Int(tool.settings.wakeWait)), value: bind(\.wakeWait), in: WorkspacesSettings.wakeRange, step: 1)
            Stepper(Lf(L("Try again %d times for windows that didn't land"), tool.settings.retries), value: bind(\.retries), in: WorkspacesSettings.retryRange)
            HStack {
                Button(L("Forget Remembered Positions…")) {
                    if System.ask("workspaces-forget", title: L("Forget remembered window positions?"), text: L("Stored windows, profiles and workspaces stay."),
                                  buttons: [L("Forget"), L("Cancel")]) == 0 {
                        tool.change { lib in for i in lib.configurations.indices { lib.configurations[i].lastKnown = []; lib.configurations[i].lastKnownAt = nil } }
                    }
                }
                Button(L("Reset Settings…")) {
                    if System.ask("workspaces-reset", title: L("Reset Workspaces settings?"), text: L("Workspaces, stored windows and display setups stay."),
                                  buttons: [L("Reset"), L("Cancel")]) == 0 { tool.resetSettings() }
                }
            }
        }
    }
}
