import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// The Window Zones page below the tool's switch and part switches.
struct ZonesSettingsPage: View {
    @ObservedObject var tool: ZonesTool
    @ObservedObject var model: AppModel

    /// A binding into the tool's settings that saves at once.
    func bind<T>(_ kp: WritableKeyPath<ZonesSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings[keyPath: kp] }, set: { v in tool.update { $0[keyPath: kp] = v } })
    }

    /// A part switch (drag, keys, edges, palette, grab, pin) is off: its card is greyed.
    func partOff(_ p: String) -> Bool {
        guard let part = ZonesTool.parts.first(where: { $0.id == p }) else { return false }
        return !ToolStates.isPartEnabled(part, of: tool.descriptor, in: model.settings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !tool.status.isEmpty {
                HStack {
                    Label(tool.status, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if tool.tapRefused { Button(L("Open Accessibility Settings")) { System.open(.accessibility) } }
                    Button(L("Dismiss")) { tool.status = "" }.buttonStyle(.link)
                }.padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }
            editorCard.anchor("zones.editor")
            dragCard.greyed(partOff("drag")).anchor("zones.drag")
            windowsCard.anchor("zones.windows")
            appearanceCard.anchor("zones.appearance")
            keyboardCard.greyed(partOff("keys")).anchor("zones.keyboard")
            edgesCard.greyed(partOff("edges")).anchor("zones.edges")
            paletteCard.greyed(partOff("palette")).anchor("zones.palette")
            placingCard.anchor("zones.placing")
            CustomActionsEditor(tool: tool).anchor("zones.actions")
            grabCard.greyed(partOff("grab")).anchor("zones.grab")
            pinCard.greyed(partOff("pin")).anchor("zones.pin")
            macOSCard
        }
    }

    // MARK: Layouts

    var editorCard: some View {
        Card(L("Layouts"), symbol: "rectangle.split.3x1") {
            HStack {
                Button(L("Open layout editor")) { tool.editor.toggle() }
                if let c = tool.commands.first(where: { $0.id == "zones.editor" }) { ShortcutField(model: model, command: c) }
            }
            ForEach(tool.displays, id: \.key) { d in
                HStack {
                    Image(systemName: d.isPortrait ? "rectangle.portrait" : "display")
                    Text(d.name)
                    Spacer()
                    Text(tool.layout(for: d).displayName).foregroundStyle(.secondary)
                }.font(.callout)
            }
            Picker(L("The editor opens on"), selection: bind(\.editorOpensOn)) {
                ForEach(EditorDisplay.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle(L("Zones span all displays"), isOn: bind(\.spanAllDisplays))
                .disabled(!Displays.canSpan(tool.displays) || tool.displays.count < 2)
            Text(tool.displays.count < 2 ? L("Needs more than one display.") : !Displays.canSpan(tool.displays)
                 ? L("Every display must use the same scaling (Retina next to non-Retina can't span).") : L("The displays act as one big area with one layout."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(L("Export Layouts…")) { exportLayouts() }
                Button(L("Import Layouts…")) { importLayouts() }
            }
            Text(L("Layouts are also in every settings backup (General › Back up & restore)."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    func exportLayouts() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "Zone Layouts.json"
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try System.write(tool.library.encoded(), to: url) } catch { tool.report(error.localizedDescription) }
    }

    func importLayouts() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let url = p.url else { return }
        do {
            let lib = try ZoneLibrary.read(Data(contentsOf: url), name: url.lastPathComponent)
            let a = System.ask("zones-import", title: L("Replace your layouts?"), text: L("The layouts in the file replace your custom layouts and which display uses which."),
                               buttons: [L("Replace"), L("Cancel")])
            if a == 0 { tool.changeLibrary { $0 = lib } }
        } catch { tool.report(error.localizedDescription) }
    }

    // MARK: Drag

    var dragCard: some View {
        Card(L("Drag windows into zones"), symbol: "hand.draw") {
            Toggle(isOn: bind(\.holdKeyToShow)) {
                VStack(alignment: .leading) {
                    Text(L("Hold a key to show zones while dragging"))
                    Text(tool.settings.holdKeyToShow ? L("Off: zones show on every drag and the key hides them.") : L("Zones show on every drag; holding the key hides them."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ModifierPicker(title: L("Key"), value: bind(\.activationKey), allowNone: false)
            Picker(L("Mouse button that also toggles zones"), selection: bind(\.mouseToggle)) {
                ForEach(MouseToggle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            ModifierPicker(title: L("Hold to fill several zones"), value: bind(\.multiSelectKey), allowNone: true)
            Toggle(L("Middle click toggles several zones"), isOn: bind(\.middleClickMultiSelect))
            Text(L("Near the line between two zones, both light up and the window fills them together (Highlight distance, per layout)."))
                .font(.caption).foregroundStyle(.secondary)
            Picker(L("When zones overlap"), selection: bind(\.overlapRule)) {
                ForEach(OverlapRule.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle(L("Show zones on all displays while dragging"), isOn: bind(\.showOnAllDisplays))
            Toggle(L("Scroll while dragging to switch layouts"), isOn: bind(\.wheelSwitchesLayouts))
            Text(L("Goes through the layouts that have a shortcut key (or all your layouts). Needs two or more.")).font(.caption).foregroundStyle(.secondary)
            Picker(L("Give a window its earlier size back"), selection: bind(\.restoreSize)) {
                ForEach(RestoreSize.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            modifierLayouts
            ForEach(tool.settings.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            Label(L("The dragged window can't be made see-through while zones show: macOS doesn't let other apps change a window's transparency. Zones are drawn half-transparent above it instead."),
                  systemImage: "info.circle").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    var modifierLayouts: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Keys that pick a layout while dragging")).font(.subheadline.bold())
            ForEach(Array(tool.settings.modifierLayouts.enumerated()), id: \.offset) { i, ml in
                HStack {
                    ModifierPicker(title: "", value: Binding(get: { ml.modifier }, set: { v in tool.update { $0.modifierLayouts[i].modifier = v } }), allowNone: false)
                    Picker("", selection: Binding(get: { ml.layoutID }, set: { v in tool.update { $0.modifierLayouts[i].layoutID = v } })) {
                        ForEach(tool.library.all.filter { !$0.isBlank }) { Text($0.displayName).tag($0.id) }
                    }.labelsHidden()
                    Button { tool.update { $0.modifierLayouts.remove(at: i) } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).accessibilityLabel(L("Remove"))
                }
            }
            if tool.settings.modifierLayouts.count < 5 {
                Button(L("Add a key…")) {
                    let used = Set(tool.settings.modifierLayouts.map(\.modifier))
                    let free = ModifierSet.all.first { !used.contains($0) } ?? .option
                    tool.update { $0.modifierLayouts.append(ModifierLayout(modifier: free, layoutID: TemplateKind.columns.layoutID)) }
                }.buttonStyle(.link)
            }
        }
    }

    // MARK: Windows

    var windowsCard: some View {
        Card(L("Which windows"), symbol: "macwindow") {
            Toggle(L("Also zone dialogs and floating panels"), isOn: bind(\.includeChildWindows))
            AppListEditor(title: L("Apps that never snap to zones"), apps: bind(\.excludedApps))
            Toggle(L("Keep zoned windows in their zones when displays or the Dock change"), isOn: bind(\.keepInZonesOnDisplayChange))
            Toggle(L("When a display gets another layout, move its zoned windows into the new zones"), isOn: bind(\.moveToNewShapes))
            Toggle(L("Open new windows in the zone their app used last"), isOn: bind(\.openInLastZone))
            Toggle(L("Open new windows on the display under the pointer (experimental)"), isOn: bind(\.openOnPointerDisplay))
            Text(L("The list is the same one drags, keyboard moves, edges and new-window placement use; it is saved with your settings and backups."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(L("Windows that can't be zoned: full-screen windows (they have their own Space), windows of excluded apps, some fixed-size windows and apps that ignore other apps' moves. The status line above says when one refuses."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Appearance

    var appearanceCard: some View {
        Card(L("How zones look"), symbol: "paintpalette") {
            Picker(L("Colours"), selection: bind(\.colors.followSystem)) {
                Text(L("Follow the system (accent colour, light or dark)")).tag(true)
                Text(L("My own colours")).tag(false)
            }
            if !tool.settings.colors.followSystem {
                HexColorRow(title: L("Highlight (drop target)"), hex: bind(\.colors.highlight))
                HexColorRow(title: L("Other zones"), hex: bind(\.colors.inactive))
                HexColorRow(title: L("Border"), hex: bind(\.colors.border))
                HexColorRow(title: L("Number"), hex: bind(\.colors.number))
            }
            NumberRow(title: L("Opacity"), value: bind(\.opacity), range: 0...100, unit: "%")
            Toggle(L("Show zone numbers"), isOn: bind(\.showNumbers))
            ZonePreview(settings: tool.settings).frame(height: 110).accessibilityLabel(L("Preview of zones with these colours"))
            Divider()
            Toggle(L("Show the layout's name when it changes"), isOn: bind(\.indicator.on))
            Group {
                Picker(L("Position"), selection: bind(\.indicator.position)) {
                    ForEach(IndicatorPosition.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                HexColorRow(title: L("Text"), hex: bind(\.indicator.textColor))
                HexColorRow(title: L("Background"), hex: bind(\.indicator.backgroundColor))
                NumberRow(title: L("Text size"), value: bind(\.indicator.textSize), range: LayoutIndicator.textSizeRange)
                NumberRow(title: L("Padding"), value: bind(\.indicator.padding), range: LayoutIndicator.paddingRange)
                NumberRow(title: L("Shown for"), value: bind(\.indicator.durationMs), range: LayoutIndicator.durationRange, unit: L("ms"))
            }.disabled(!tool.settings.indicator.on)
        }
    }

    // MARK: Keyboard

    var keyboardCard: some View {
        Card(L("Keyboard"), symbol: "keyboard") {
            Toggle(L("Move the front window between zones with ⌃⌥⌘ and the arrow keys"), isOn: bind(\.keyboardMoves))
            Picker(L("Arrows move"), selection: bind(\.keyboardMode)) {
                ForEach(ZoneMath.KeyboardMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }.disabled(!tool.settings.keyboardMoves)
            Toggle(L("Continue on the next display after the last zone"), isOn: bind(\.keyboardAcrossDisplays)).disabled(!tool.settings.keyboardMoves)
            Text(L("⌃⌥ with the arrows stays with Grabwell Hotkeys (halves and quarters); zones use ⌃⌥⌘. Relative mode adds ⌃⌥⌘⇧ arrows to grow a window over the next zone."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(L("Switch between windows in the same zone (⌃⌥⌘ ] and [)"), isOn: bind(\.switchStackedWindows))
            Toggle(L("Quick layout switch: ⌃⌥⌘ and a layout's number key"), isOn: bind(\.quickLayoutSwitch))
            Toggle(L("Flash the zones after a quick switch"), isOn: bind(\.flashOnQuickSwitch)).disabled(!tool.settings.quickLayoutSwitch)
            Toggle(L("Rotate all windows across displays (⌃⌥⌘ . and ,)"), isOn: bind(\.rotateAcrossDisplays))
            let cmds = tool.commands.filter { $0.defaultShortcut != nil || $0.id == "zones.grid" || $0.id == "zones.actions" }
            ForEach(cmds) { c in
                HStack {
                    Text(c.title).font(.callout)
                    Spacer()
                    ShortcutField(model: model, command: c)
                }
            }
        }
    }

    // MARK: Edges

    var edgesCard: some View {
        Card(L("Snap at screen edges and corners"), symbol: "square.dashed") {
            Text(L("Switch on “Snap at screen edges” above. Drag a window until the pointer touches an edge or corner: an outline shows where it goes; let go to place it."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(L("Wait before showing"))
                Slider(value: bind(\.edgeSnapDelay), in: ZonesSettings.delayRange, step: 0.1)
                Text(Lf(L("%.1f s"), tool.settings.edgeSnapDelay)).monospacedDigit()
            }
            Toggle(L("Ignore edges next to another display"), isOn: bind(\.ignoreSharedEdges))
            ForEach(EdgeZone.allCases, id: \.self) { z in
                Picker(z.title, selection: Binding(get: { tool.settings.edgeAction(z).id }, set: { v in tool.update { $0.edgeActions[z.rawValue] = EdgeAction(id: v) } })) {
                    Text(L("Nothing")).tag("-")
                    ForEach(Placement.allCases, id: \.self) { Text($0.title).tag(EdgeAction.placement($0).id) }
                    ForEach(ActionEngine.flatten(tool.settings.customActions).filter { $0.kind != .header && $0.kind != .separator }) { a in
                        Text((a.kind == .folder ? "📁 " : "") + a.displayName).tag(EdgeAction.custom(a.id).id)
                    }
                }
            }
            Text(L("A folder on the middle of an edge shows its actions as a menu: slide along the edge to choose.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Palette

    var paletteCard: some View {
        Card(L("Palette on the title buttons"), symbol: "circle.grid.3x3") {
            Picker(L("Show it over the"), selection: bind(\.paletteButton)) {
                ForEach(TitleButton.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            HStack {
                Text(L("Wait before showing"))
                Slider(value: bind(\.paletteDelay), in: ZonesSettings.delayRange, step: 0.1)
                Text(Lf(L("%.1f s"), tool.settings.paletteDelay)).monospacedDigit()
            }
            NumberRow(title: L("Icon size"), value: bind(\.paletteSize), range: ZonesSettings.paletteSizeRange)
            PalettePreview(tool: tool).accessibilityLabel(L("Preview of the palette"))
            Text(L("Hold ⌘ before hovering to get macOS's own green-button menu instead. Hold ⌥ (or drag an icon a little) for quarters; drag an icon towards another display to place the window there."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker(L("Clicking that button"), selection: bind(\.titleClick)) {
                ForEach(TitleClick.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            PaletteItemsEditor(tool: tool)
        }
    }

    /// Settings every way of placing windows shares (so never greyed with one part's switch).
    var placingCard: some View {
        Card(L("Placing windows"), symbol: "square.grid.3x2") {
            HStack {
                Text(L("Grid"))
                Stepper(Lf(L("%d columns"), tool.settings.gridColumns), value: bind(\.gridColumns), in: 1...GridChooser.maxSize)
                Stepper(Lf(L("%d rows"), tool.settings.gridRows), value: bind(\.gridRows), in: 1...GridChooser.maxSize)
            }
            Picker(L("A grid opened by keyboard starts"), selection: bind(\.gridStart)) {
                ForEach(GridChooser.Start.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker(L("Outline of previews"), selection: bind(\.outline)) {
                ForEach(OutlineStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            HStack {
                Text(L("Darken the rest of the screen"))
                Slider(value: bind(\.dimOthers), in: 0...0.8)
                Text(tool.settings.dimOthers == 0 ? L("Off") : "\(Int(tool.settings.dimOthers * 100))%").monospacedDigit()
            }
            Stepper(Lf(L("Gap between placed windows: %d points"), tool.settings.gap), value: bind(\.gap), in: 0...100)
            Toggle(L("Gap at the display edges too"), isOn: bind(\.gapAtEdges)).disabled(tool.settings.gap == 0)
            Toggle(L("Leave room for the Stage Manager strip"), isOn: bind(\.avoidStageManager))
        }
    }

    // MARK: Grab and move

    var grabCard: some View {
        Card(L("Grab and move"), symbol: "hand.point.up.left") {
            ModifierPicker(title: L("Hold and drag anywhere in a window"), value: bind(\.grab.modifier), allowNone: false)
            Toggle(L("Right-drag with the same keys to resize from the nearest edge or corner"), isOn: bind(\.grab.resizeWithModifier))
            if !tool.settings.grab.resizeWithModifier {
                Text(L("Off: the keys with a right-click reach the app as a normal right-click (context menus keep working)."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ModifierPicker(title: L("Add this key to move the far edge instead"), value: bind(\.grab.oppositeEdgeKey), allowNone: true)
                .disabled(!tool.settings.grab.resizeWithModifier)
            Toggle(L("Move the window under the pointer while keys are held (no click)"), isOn: bind(\.grab.hoverMove))
            ModifierPicker(title: L("Keys"), value: bind(\.grab.hoverMoveModifier), allowNone: false).disabled(!tool.settings.grab.hoverMove)
            Toggle(L("Resize the window under the pointer while keys are held"), isOn: bind(\.grab.hoverResize))
            Group {
                ModifierPicker(title: L("Keys"), value: bind(\.grab.hoverResizeModifier), allowNone: false)
                Picker(L("Resize"), selection: bind(\.grab.hoverResizeMode)) {
                    ForEach(HoverResizeMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }.disabled(!tool.settings.grab.hoverResize)
            Toggle(L("Show an outline while moving"), isOn: bind(\.grab.showOutline))
            Toggle(L("Show the position and size"), isOn: bind(\.grab.showGeometry))
            Toggle(L("Bring a grabbed window to the front"), isOn: bind(\.grab.bringToFront))
            Toggle(L("Do nothing while a full-screen app is in front (games)"), isOn: bind(\.grab.skipFullScreenFront))
            AppListEditor(title: L("Apps whose windows are never grabbed"), apps: bind(\.grab.excludedApps))
            TypedLinesField(title: L("Also never grabbed (typed, one per line)"),
                            hint: L("An app's name or bundle id, or part of a window title. Case doesn't matter; applies as you type."),
                            text: bind(\.grab.excludedText))
            AppListEditor(title: L("Apps in front of which the keys are left alone"), apps: bind(\.grab.untouchedApps))
            TypedLinesField(title: L("Also left alone in front of (typed, one per line)"),
                            hint: L("An app's name or bundle id, or part of the front window's title."),
                            text: bind(\.grab.untouchedText))
            ForEach(tool.settings.grab.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            Text(L("Trackpads: click-and-drag works as with a mouse (or use hover move, no click needed). One-finger and two-finger gestures without clicking aren't offered: macOS has no public way to read them for other apps' windows."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Pin a copy

    var pinCard: some View {
        Card(L("Pin a copy on top"), symbol: "pin") {
            Text(L("macOS doesn't let one app keep another app's window above the rest. This floats a live copy of the window instead, marked “Copy”. Click the copy to use the real window; when you leave it, the copy comes back. Protected video shows black in a copy."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let c = tool.commands.first(where: { $0.id == "zones.pin" }) {
                HStack { Text(c.title).font(.callout); Spacer(); ShortcutField(model: model, command: c) }
            }
            Text(L("The see-through keys (⌃⌥⌘= and ⌃⌥⌘- unless you change them) are taken only while the pointer is over a copy or its window is in front; otherwise the keys reach the app."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(L("Border around each copy"), isOn: bind(\.pin.border))
            Group {
                Picker(L("Border colour"), selection: bind(\.pin.borderFollowsAccent)) {
                    Text(L("Accent colour")).tag(true)
                    Text(L("My own")).tag(false)
                }
                if !tool.settings.pin.borderFollowsAccent { HexColorRow(title: L("Colour"), hex: bind(\.pin.borderColor)) }
                NumberRow(title: L("Opacity"), value: bind(\.pin.borderOpacity), range: 0...100, unit: "%")
                NumberRow(title: L("Thickness"), value: bind(\.pin.borderThickness), range: PinSettings.thicknessRange, unit: L("points"))
            }.disabled(!tool.settings.pin.border)
            Toggle(L("Play a sound when pinning and unpinning"), isOn: bind(\.pin.sounds))
            Toggle(L("Do nothing while a full-screen app is in front (games)"), isOn: bind(\.pin.skipFullScreenFront))
            Toggle(L("Pin the window again when its app opens again"), isOn: bind(\.pin.repinOnReopen))
            AppListEditor(title: L("Apps that can't be pinned"), apps: Binding(get: { tool.settings.pin.excludedApps }, set: { v in
                tool.update { $0.pin.excludedApps = v }
                for c in tool.pins.pinned where AppRef.matches(v, bundleID: c.window.bundleID, name: c.window.appName) { tool.pins.unpin(c) }
            }))
            if !tool.pins.pinned.isEmpty {
                Text(Lf(L("%d pinned now"), tool.pins.pinned.count)).font(.callout)
                Button(L("Unpin all")) { tool.pins.unpinAll() }
            }
        }
    }

    var macOSCard: some View {
        let t = System.macOSTiling
        return Card(L("macOS's own tiling"), symbol: "apple.logo") {
            Text(L("macOS also tiles windows when you drag them to a screen edge (with ⌥ to show tiles sooner) and offers places in the green button's menu. Zones use ⇧ while dragging, so both can live together. If both react to the same drag, switch off “Drag windows to screen edges to tile” in System Settings › Desktop & Dock."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(t.edgeTiling ? L("macOS edge tiling: on") : L("macOS edge tiling: off")).font(.callout)
                Text(t.stageManager ? L("Stage Manager: on") : L("Stage Manager: off")).font(.callout)
                Spacer()
                Button(L("Open Desktop & Dock")) { System.openDesktopAndDock() }
            }
        }
    }
}

// MARK: - Small shared controls

/// Picks a set of modifier keys (⌃ ⌥ ⇧ ⌘ fn) as toggle buttons.
struct ModifierPicker: View {
    let title: String
    @Binding var value: ModifierSet
    var allowNone = true
    var body: some View {
        HStack {
            if !title.isEmpty { Text(title) }
            Spacer(minLength: 4)
            ForEach([(ModifierSet.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"), (.function, "fn")], id: \.1) { m, label in
                Toggle(label, isOn: Binding(get: { value.contains(m) }, set: { on in
                    var v = value
                    if on { v.insert(m) } else { v.remove(m) }
                    if !v.isEmpty || allowNone { value = v }
                }))
                .toggleStyle(.button)
                .accessibilityLabel([ModifierSet.control: L("Control"), .option: L("Option"), .shift: L("Shift"), .command: L("Command"), .function: L("Function")][m] ?? label)
            }
        }
    }
}

/// A colour well bound to "#RRGGBB".
struct HexColorRow: View {
    let title: String
    @Binding var hex: String
    var body: some View {
        ColorPicker(title, selection: Binding(get: { Color(nsColor: NSColor(hex: hex)) }, set: { hex = NSColor($0).hexString }), supportsOpacity: false)
    }
}

/// A list of apps with Add (running apps or any app from a folder) and Remove.
struct AppListEditor: View {
    let title: String
    @Binding var apps: [AppRef]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.bold())
            if apps.isEmpty { Text(L("None")).font(.caption).foregroundStyle(.secondary) }
            ForEach(apps) { a in
                HStack {
                    Text(a.name)
                    Text(a.bundleID).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { apps.removeAll { $0.id == a.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).accessibilityLabel(Lf(L("Remove %@"), a.name))
                }
            }
            Menu(L("Add App")) {
                let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
                    .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
                ForEach(running, id: \.processIdentifier) { app in
                    Button(app.localizedName ?? "?") { add(AppRef(bundleID: app.bundleIdentifier ?? "", name: app.localizedName ?? "?")) }
                }
                Divider()
                Button(L("Choose an App…")) {
                    let p = NSOpenPanel()
                    p.allowedContentTypes = [.application]
                    p.directoryURL = URL(fileURLWithPath: "/Applications")
                    if p.runModal() == .OK, let u = p.url, let b = Bundle(url: u) {
                        add(AppRef(bundleID: b.bundleIdentifier ?? "", name: FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")))
                    }
                }
            }.fixedSize()
        }
    }
    func add(_ a: AppRef) { if !apps.contains(where: { $0.id == a.id }) { apps.append(a) } }
}

/// A small mock layout with the chosen colours and opacity.
struct ZonePreview: View {
    let settings: ZonesSettings
    @Environment(\.colorScheme) var scheme
    var body: some View {
        let p = ZonePalette(settings, dark: scheme == .dark)
        Canvas { ctx, size in
            let rects = ZoneMath.rects(ZoneTemplates.zones(.priorityGrid, count: 3), spacing: 6, in: CGRect(origin: .zero, size: size))
            for (i, r) in rects.enumerated() {
                let on = i == 1
                let path = Path(roundedRect: r, cornerRadius: 6)
                ctx.fill(path, with: .color(Color(nsColor: (on ? p.highlight : p.inactive).withAlphaComponent(p.opacity * (on ? 1 : 0.8)))))
                ctx.stroke(path, with: .color(Color(nsColor: p.border)), lineWidth: 2)
                if settings.showNumbers {
                    ctx.draw(Text("\(i + 1)").font(.title2.bold()).foregroundColor(on ? .white : Color(nsColor: p.number)), at: CGPoint(x: r.midX, y: r.midY))
                }
            }
        }
        .background(LinearGradient(colors: [.blue.opacity(0.4), .purple.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// The palette at its chosen size over a mock title bar.
struct PalettePreview: View {
    @ObservedObject var tool: ZonesTool
    var body: some View {
        // Side by side when there is room; stacked, then scrolling sideways on narrow windows.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) { lights; wells }
            VStack(alignment: .leading, spacing: 8) { lights; wells }
            VStack(alignment: .leading, spacing: 8) { lights; ScrollView(.horizontal) { wells } }
        }
    }

    var lights: some View {
        HStack(spacing: 6) {
            Circle().fill(.red).frame(width: 12, height: 12)
            Circle().fill(.yellow).frame(width: 12, height: 12)
            Circle().fill(.green).frame(width: 12, height: 12)
                .overlay(Circle().stroke(Color.accentColor, lineWidth: tool.settings.paletteButton == .zoom ? 2 : 0))
        }.padding(8).background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
    }

    var wells: some View {
        let s = CGFloat(tool.settings.paletteSize)
        return HStack(spacing: 4) {
            ForEach(tool.settings.paletteItems.filter { !$0.hidden }.prefix(7)) { item in
                Image(systemName: tool.palette.symbol(item, option: false)).font(.system(size: s * 0.55))
                    .frame(width: s, height: s).background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
            }
        }.padding(6).background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial))
    }
}

/// Order, hide and add palette wells (standard ones can be hidden but not removed).
struct PaletteItemsEditor: View {
    @ObservedObject var tool: ZonesTool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("On the palette")).font(.subheadline.bold())
            ForEach(Array(tool.settings.paletteItems.enumerated()), id: \.element.id) { i, item in
                HStack {
                    Image(systemName: tool.palette.symbol(item, option: false)).frame(width: 22)
                    Text(tool.palette.title(item)).foregroundStyle(item.hidden ? .secondary : .primary)
                    Spacer()
                    Button { tool.update { $0.paletteItems.swapAt(i, i - 1) } } label: { Image(systemName: "chevron.up") }.disabled(i == 0)
                        .buttonStyle(.borderless).accessibilityLabel(L("Move up"))
                    Button { tool.update { $0.paletteItems.swapAt(i, i + 1) } } label: { Image(systemName: "chevron.down") }.disabled(i == tool.settings.paletteItems.count - 1)
                        .buttonStyle(.borderless).accessibilityLabel(L("Move down"))
                    if item.isStandard {
                        Toggle(L("Show"), isOn: Binding(get: { !item.hidden }, set: { v in tool.update { $0.paletteItems[i].hidden = !v } })).toggleStyle(.checkbox)
                    } else {
                        Button { tool.update { $0.paletteItems.remove(at: i) } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel(L("Remove from the palette"))
                    }
                }.font(.callout)
            }
            Menu(L("Add a custom action")) {
                ForEach(ActionEngine.flatten(tool.settings.customActions).filter { $0.kind != .header && $0.kind != .separator }) { a in
                    Button(a.displayName) { tool.update { s in if !s.paletteItems.contains(where: { $0.id == "custom.\(a.id)" }) { s.paletteItems.append(PaletteItem(id: "custom.\(a.id)")) } } }
                }
            }.fixedSize()
            Toggle(L("Open the custom actions menu on hover"), isOn: Binding(get: { tool.settings.customMenuOnHover }, set: { v in tool.update { $0.customMenuOnHover = v } }))
        }
    }
}

// MARK: - Custom actions editor

struct CustomActionsEditor: View {
    @ObservedObject var tool: ZonesTool
    @State private var selected: String?
    @State private var deleted: [CustomAction] = []
    @Environment(\.undoManager) private var undoManager

    var list: [CustomAction] { tool.settings.customActions }
    /// Folding a folder isn't an edit (no undo step).
    func change(_ f: (inout [CustomAction]) -> Void) { tool.update { f(&$0.customActions) } }
    /// An edit the Edit menu can undo and redo, named in the menu ("Undo Delete “Thirds”").
    func edit(_ title: String, _ f: (inout [CustomAction]) -> Void) { tool.changeActions(title, undo: undoManager, f) }
    func name(_ id: String) -> String { ActionEngine.find(id, in: list)?.displayName ?? "" }

    var body: some View {
        Card(L("Custom actions"), symbol: "slider.horizontal.below.rectangle") {
            Text(L("Your own places and moves for the palette, the edge zones and the action chooser. A name starting with “.” hides it from menus. Shortcuts for them belong to Grabwell Hotkeys."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(ActionTree.rows(list), id: \.action.id) { row in
                let a = row.action
                HStack(spacing: 6) {
                    if a.isContainer {
                        Button { change { ActionTree.update(&$0, a.id) { $0.collapsed.toggle() } } } label: { Image(systemName: a.collapsed ? "chevron.right" : "chevron.down") }
                            .buttonStyle(.borderless).accessibilityLabel(a.collapsed ? L("Expand") : L("Collapse"))
                    } else { Spacer().frame(width: 14) }
                    Image(systemName: a.kind.symbol).frame(width: 18)
                    Text(a.kind == .separator ? "———" : a.displayName).foregroundStyle(a.hiddenFromMenus ? .secondary : .primary)
                    Text(a.kind.title).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.leading, CGFloat(row.level) * 18)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5).fill(selected == a.id ? Color.accentColor.opacity(0.18) : .clear))
                .contentShape(Rectangle())
                .onTapGesture { selected = a.id }
                .contextMenu { rowMenu(a) }
            }
            HStack {
                Menu(L("New Custom Action")) {
                    ForEach(CustomAction.Kind.allCases, id: \.self) { k in
                        Button(k.title) { add(k) }
                    }
                }.fixedSize()
                if let id = selected {
                    Button(L("Duplicate")) { edit(Lf(L("Duplicate “%@”"), name(id))) { _ = ActionTree.duplicate(&$0, id) } }
                    Button { edit(Lf(L("Move “%@”"), name(id))) { ActionTree.move(&$0, id, up: true) } } label: { Image(systemName: "arrow.up") }.accessibilityLabel(L("Move up"))
                    Button { edit(Lf(L("Move “%@”"), name(id))) { ActionTree.move(&$0, id, up: false) } } label: { Image(systemName: "arrow.down") }.accessibilityLabel(L("Move down"))
                    Button(L("Delete"), role: .destructive) { delete(id) }
                }
                Spacer()
                if !deleted.isEmpty {
                    Menu(L("Recently Deleted")) {
                        ForEach(deleted) { d in Button(d.displayName) { edit(Lf(L("Restore “%@”"), d.displayName)) { $0.append(d) }; deleted.removeAll { $0.id == d.id } } }
                    }.fixedSize()
                }
            }
            if let id = selected, let a = ActionEngine.find(id, in: list) {
                Divider()
                ActionDetail(action: a, tool: tool) { new in
                    edit(new.name != a.name ? Lf(L("Rename “%@”"), a.displayName) : Lf(L("Change “%@”"), a.displayName)) { ActionTree.update(&$0, id) { $0 = new } }
                }
            }
        }
    }

    @ViewBuilder func rowMenu(_ a: CustomAction) -> some View {
        Button(L("Duplicate")) { edit(Lf(L("Duplicate “%@”"), a.displayName)) { _ = ActionTree.duplicate(&$0, a.id) } }
        Button(L("Wrap in Folder")) { edit(L("Wrap in Folder")) { ActionTree.wrapInFolder(&$0, a.id, folderName: L("Folder")) } }
        Button(L("Add to the Palette")) { tool.update { s in if !s.paletteItems.contains(where: { $0.id == "custom.\(a.id)" }) { s.paletteItems.append(PaletteItem(id: "custom.\(a.id)")) } } }
        Divider()
        Button(L("Delete"), role: .destructive) { delete(a.id) }
    }

    func add(_ k: CustomAction.Kind) {
        var a = CustomAction(name: k == .separator ? "" : k.title, kind: k)
        if k == .moveResize { a.rect = UnitRect(0.25, 0.1, 0.5, 0.8) }
        let parent: String? = selected.flatMap { id in ActionEngine.find(id, in: list).map { $0.isContainer ? id : ActionTree.parent(of: id, in: list) } } ?? nil
        edit(Lf(L("New %@"), k.title)) { ActionTree.insert(a, into: &$0, parent: parent) }
        selected = a.id
    }

    /// Deleted actions stay in Recently Deleted (the last 10) until the app quits.
    func delete(_ id: String) {
        var removed: CustomAction?
        edit(Lf(L("Delete “%@”"), name(id))) { removed = ActionTree.remove(&$0, id) }
        if let removed { deleted.insert(removed, at: 0); deleted = Array(deleted.prefix(10)) }
        tool.update { $0.paletteItems.removeAll { $0.id == "custom.\(id)" } }
        selected = nil
    }
}

/// The fields of one custom action.
struct ActionDetail: View {
    let action: CustomAction
    @ObservedObject var tool: ZonesTool
    let save: (CustomAction) -> Void

    func bind<T>(_ kp: WritableKeyPath<CustomAction, T>) -> Binding<T> {
        Binding(get: { action[keyPath: kp] }, set: { v in var a = action; a[keyPath: kp] = v; save(a) })
    }
    func percent(_ kp: WritableKeyPath<UnitRect, Double>) -> Binding<Int> {
        Binding(get: { Int((action.rect[keyPath: kp] * 100).rounded()) }, set: { v in var a = action; a.rect[keyPath: kp] = Double(max(0, min(100, v))) / 100; save(a) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(L("Name"), text: bind(\.name))
            switch action.kind {
            case .moveResize:
                Text(L("Where the window goes, in % of the display:")).font(.caption)
                HStack { NumberField(title: L("Left"), value: percent(\.x)); NumberField(title: L("Top"), value: percent(\.y)); NumberField(title: L("Width"), value: percent(\.w)); NumberField(title: L("Height"), value: percent(\.h)) }
                LayoutPreview(layout: ZoneLayout(id: "p", name: "", type: .canvas, zones: [action.rect])).frame(height: 80)
                Button(L("Use Active Window Frame")) {
                    guard let w = System.focusedWindow(), let f = w.frame, let d = tool.display(of: w) else { return }
                    var a = action; a.rect = UnitRect.of(f, in: d.visibleFrame).rounded; save(a)
                }
            case .move, .resize, .grow, .shrink:
                HStack {
                    NumberField(title: action.kind == .resize ? L("Width") : L("Across"), value: Binding(get: { Int(action.amountX) }, set: { v in var a = action; a.amountX = Double(v); save(a) }))
                    NumberField(title: action.kind == .resize ? L("Height") : L("Down"), value: Binding(get: { Int(action.amountY) }, set: { v in var a = action; a.amountY = Double(v); save(a) }))
                    Picker("", selection: bind(\.unit)) { ForEach(CustomAction.Unit.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
                }
                if action.kind == .move { Toggle(L("Stay inside the display"), isOn: bind(\.confine)) }
                if action.kind == .resize { Text(L("0 keeps that side as it is.")).font(.caption).foregroundStyle(.secondary) }
                if action.kind != .move { anchorPicker(action.kind == .resize ? L("Keep in place") : L("Towards")) }
                if action.kind == .resize { Toggle(L("Then centre it"), isOn: bind(\.centerAfter)) }
            case .moveToEdge:
                anchorPicker(L("Edge or corner"))
                Toggle(L("Keep the other position (off: middle of that edge)"), isOn: bind(\.keepOtherAxis))
            case .moveToDisplay:
                Picker(L("Display"), selection: bind(\.direction)) { ForEach(Direction.allCases, id: \.self) { Text($0.title).tag($0) } }
                Toggle(L("Resize proportionally (same share of the screen)"), isOn: bind(\.proportional))
                Toggle(L("Loop through displays"), isOn: bind(\.loop))
            case .center:
                Picker(L("Centre"), selection: bind(\.centerStyle)) { ForEach(CenterStyle.allCases, id: \.self) { Text($0.title).tag($0) } }
            case .placement:
                Picker(L("Position"), selection: bind(\.placement)) { ForEach(Placement.allCases, id: \.self) { Text($0.title).tag($0) } }
            case .useGrid:
                HStack {
                    NumberField(title: L("Columns (0 = standard)"), value: bind(\.gridColumns))
                    NumberField(title: L("Rows (0 = standard)"), value: bind(\.gridRows))
                }
            case .chain:
                Picker(L("Each use"), selection: bind(\.chainMode)) { ForEach(CustomAction.ChainMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                Text(L("Add steps by choosing the chain and then New Custom Action.")).font(.caption).foregroundStyle(.secondary)
            case .folder:
                Text(L("Add actions by choosing the folder and then New Custom Action. On the palette and edges a folder opens as a menu.")).font(.caption).foregroundStyle(.secondary)
                if let ws = tool.model.module("workspaces") as? WorkspacesTool, tool.model.isActive(ws.descriptor),
                   action.children.contains(where: { $0.kind == .moveResize }) {
                    Button(L("Make a Workspace from This Folder")) { ws.compile(action) }
                        .help(L("Its Move and resize actions become one layout: the front windows fill them in order."))
                }
            case .revert:
                Text(L("Back to the size and place the window had before this tool first moved it.")).font(.caption).foregroundStyle(.secondary)
            case .layout:
                let ws = tool.model.module("workspaces") as? WorkspacesTool
                Picker(L("Workspace"), selection: bind(\.layoutID)) {
                    Text(L("Choose…")).tag("")
                    ForEach(ws?.library.workspaces ?? []) { Text($0.name).tag($0.id) }
                }
                Text(L("Arranges the open windows as the workspace says (apps aren't launched). Make workspaces in Workspaces › Open editor."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .toggleFullScreen, .header, .separator: EmptyView()
            }
        }
    }

    func anchorPicker(_ title: String) -> some View {
        Picker(title, selection: bind(\.anchor)) { ForEach(CustomAction.Anchor.allCases, id: \.self) { Text($0.title).tag($0) } }
    }
}

struct NumberField: View {
    let title: String
    @Binding var value: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, value: $value, format: .number).frame(width: 70).labelsHidden()
        }
    }
}
