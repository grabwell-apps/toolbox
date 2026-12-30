import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// Presenter Tools' page below the tool's switch and part switches.
struct PresenterSettingsPage: View {
    @ObservedObject var tool: PresenterTool
    @ObservedObject var model: AppModel
    /// Re-read every 2 s while the page shows (live permission check).
    @State private var inputMonitoring = PermissionStatus.unknown
    @State private var screenRecording = PermissionStatus.unknown
    @State private var showKeys = false

    func bind<T>(_ kp: WritableKeyPath<PresenterSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings[keyPath: kp] }, set: { v in tool.update { $0[keyPath: kp] = v } })
    }
    func intBind(_ kp: WritableKeyPath<PresenterSettings, Int>) -> Binding<Double> {
        Binding(get: { Double(tool.settings[keyPath: kp]) }, set: { v in tool.update { $0[keyPath: kp] = Int(v.rounded()) } })
    }
    func shortcutRow(_ id: String, _ title: String) -> some View {
        HStack {
            Text(title).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let c = tool.commands.first(where: { $0.id == "presenter.\(id)" }) { ShortcutField(model: model, command: c) }
        }
    }
    func partEnabled(_ p: String) -> Bool {
        guard let part = tool.descriptor.parts.first(where: { $0.id == p }) else { return false }
        return ToolStates.isPartEnabled(part, of: tool.descriptor, in: model.settings)
    }
    func note(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !tool.status.isEmpty {
                HStack(alignment: .top) {
                    Label(tool.status, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("Dismiss")) { tool.status = "" }.buttonStyle(.link)
                }.padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }
            permissionsCard.anchor("presenter.permissions")
            keysCard.greyed(!partEnabled("keys")).anchor("presenter.keys")
            drawCard.greyed(!partEnabled("draw")).anchor("presenter.draw")
            zoomCard.greyed(!partEnabled("zoom")).anchor("presenter.zoom")
            breakCard.greyed(!partEnabled("breaktimer")).anchor("presenter.break")
            fontCard.anchor("presenter.font")
            cursorCard.anchor("presenter.cursor")
            HStack {
                Spacer()
                Button(L("Reset Settings…")) {
                    if System.ask("presenter-reset", title: L("Reset Presenter Tools settings?"), text: L("Shortcuts stay."), buttons: [L("Reset"), L("Cancel")]) == 0 { tool.resetSettings() }
                }
            }
        }
        .onAppear(perform: recheck)
        // Permissions change in System Settings: read them again when the app comes back to the front (no polling).
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in recheck() }
    }

    func recheck() {
        let i = System.permissionStatus(.inputMonitoring), s = System.permissionStatus(.screenRecording)
        if i != inputMonitoring { inputMonitoring = i }
        if s != screenRecording { screenRecording = s }
        if i == .granted { tool.recheckPermission() }
    }

    // MARK: Permissions

    var permissionsCard: some View {
        Card(L("Permissions"), symbol: "lock.shield") {
            permissionRow(.inputMonitoring, inputMonitoring, L("Keystroke display: to see the keys you press in other apps."), ask: System.requestInputMonitoring)
            permissionRow(.screenRecording, screenRecording, L("Zoom, drawing on a still picture, the blur pen and the faded-desktop break background: to take a picture of the screen."),
                          ask: System.requestScreenRecording)
            note(L("Nothing is asked until you press a button here or start a tool that needs it. Drawing over the live screen and the break timer need no permission."))
            note(L("Keys typed into password fields are never shown: macOS hides them from every app, and the display says “Password field: keys hidden” instead."))
        }
    }

    func permissionRow(_ p: Permission, _ st: PermissionStatus, _ why: String, ask: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(p.title, systemImage: st.symbol).foregroundStyle(st == .granted ? Color.green : Color.orange).font(.callout.bold())
                Text(st.title).font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
            note(why)
            if st != .granted {
                WrapRow {
                    Button(L("Ask macOS")) { ask() }
                    Button(L("Open Privacy Settings")) { System.open(System.Pane.forPermission(p)) }
                }
            }
        }
    }

    // MARK: Keystroke display

    var keysCard: some View {
        let k = tool.settings.keys
        return Card(L("Keystroke display"), symbol: "keyboard") {
            HStack {
                Button(tool.casting ? L("Stop Showing Keystrokes") : L("Show Keystrokes")) { tool.toggleCasting() }
                if tool.waitingForPermission { Label(L("Waiting for Input Monitoring"), systemImage: "hourglass").font(.caption).foregroundStyle(.orange) }
                Spacer()
            }
            shortcutRow("keys", L("Shortcut to start or stop"))
            Toggle(Lf(L("Show keystrokes when %@ starts"), AppInfo.name), isOn: bind(\.keys.startAtLaunch))
            FitPicker(L("Style"), selection: bind(\.keys.style), segmented: true) {
                ForEach(KeyStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            switch k.style {
            case .bubbles:
                FitPicker(L("Show"), selection: bind(\.keys.filter)) {
                    ForEach(KeyFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle(L("Show the character ⇧ and ⌥ type instead of their symbols"), isOn: bind(\.keys.applyModifiers))
                FitPicker(L("Mouse clicks"), selection: bind(\.keys.clicks)) {
                    ForEach(ClickDisplay.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                LabeledSlider(title: L("Text size"), value: intBind(\.keys.fontSize), range: Double(KeystrokeSettings.fontRange.lowerBound)...Double(KeystrokeSettings.fontRange.upperBound))
                LabeledSlider(title: L("Pause that starts a new bubble (ms)"), value: intBind(\.keys.lineBreakDelayMs), range: 0...3000, step: 50)
            case .singleLine:
                Toggle(L("Every key (off: only ⌘ and ⌃ shortcuts)"), isOn: bind(\.keys.singleLineAllKeys))
                LabeledSlider(title: L("Text size"), value: intBind(\.keys.fontSize), range: Double(KeystrokeSettings.fontRange.lowerBound)...Double(KeystrokeSettings.fontRange.upperBound))
            case .heldKeys:
                FitPicker(L("Show"), selection: bind(\.keys.heldWhich)) {
                    ForEach(HeldKeysWhich.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle(L("Include fn"), isOn: bind(\.keys.heldIncludeFn))
                Toggle(L("Grow from the right edge"), isOn: bind(\.keys.heldAnchorRight))
                LabeledSlider(title: L("Text size"), value: intBind(\.keys.heldFontSize), range: 20...200, step: 2)
                LabeledSlider(title: L("Bubble size"), value: intBind(\.keys.heldBubbleSize), range: 40...240, step: 2)
                LabeledSlider(title: L("Corner radius"), value: intBind(\.keys.heldCornerRadius), range: 0...60)
                Toggle(L("Text shadow"), isOn: bind(\.keys.heldShadow))
            }
            if k.style != .heldKeys {
                LabeledSlider(title: L("Stays after the last key (ms)"), value: intBind(\.keys.lingerMs), range: 0...10000, step: 100)
                LabeledSlider(title: L("Fades out over (ms)"), value: intBind(\.keys.fadeMs), range: 0...3000, step: 50)
            }
            AlphaColorRow(title: L("Bubble colour"), hex: bind(\.keys.bubbleColor))
            AlphaColorRow(title: L("Text colour"), hex: bind(\.keys.textColor))
            HStack {
                note(L("Drag a bubble to move the display; it stays there next time. If that place is no longer on any screen, it comes back to the bottom left."))
                Spacer()
                Button(L("Reset Position")) { tool.resetKeyPosition() }.disabled(k.position == nil)
            }
        }
    }

    // MARK: Drawing

    var drawCard: some View {
        Card(L("Draw on screen"), symbol: "scribble.variable") {
            shortcutRow("draw", L("Hold to draw, tap to keep drawing on"))
            note(L("Hold the shortcut and draw; let go and the drawings stay a moment, then fade. A short tap keeps drawing on until ⎋, a right click or the shortcut again."))
            LabeledSlider(title: L("A press shorter than this is a tap (ms)"), value: intBind(\.draw.tapMs), range: 150...1000, step: 50)
            LabeledSlider(title: L("Drawings stay after letting go (s, 0 = until cleared)"), value: intBind(\.draw.keepAfterReleaseSeconds), range: 0...30)
            shortcutRow("clear", L("Clear drawings left on screen"))
            FitPicker(L("Let clicks through to apps while"), selection: bind(\.draw.passThrough)) {
                ForEach(PassThroughKey.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle(L("Draw on a still picture of the screen (needs Screen Recording)"), isOn: bind(\.draw.freezeScreen))
            Toggle(L("Show the tool palette"), isOn: bind(\.draw.showPalette))
            Toggle(L("Show the tool and pen next to the pointer"), isOn: bind(\.draw.showToolHint))
            Toggle(L("Keep drawings for next time until cleared"), isOn: bind(\.draw.rememberDrawings))
            FitPicker(L("Drawings erase themselves"), selection: bind(\.draw.autoErase)) {
                ForEach(AutoErase.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if tool.settings.draw.autoErase == .afterSeconds {
                LabeledSlider(title: L("After (s)"), value: intBind(\.draw.autoEraseSeconds), range: 1...60)
            }
            FitPicker(L("Pen colour"), selection: bind(\.draw.color)) {
                ForEach(PenColor.allCases, id: \.self) { Text("\($0.title) (\(String($0.key).uppercased()))").tag($0) }
            }
            LabeledSlider(title: L("Line width"), value: intBind(\.draw.width), range: 1...40)
            LabeledSlider(title: L("Text size"), value: intBind(\.draw.textSize), range: 10...160, step: 2)
            LabeledSlider(title: L("Fill opacity of filled shapes"), value: bind(\.draw.fillOpacity), range: 0.1...0.9, step: 0.05, format: "%.2f")
            FavouriteColoursRow(favourites: bind(\.draw.favourites))
            DisclosureGroup(isExpanded: $showKeys) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(DrawKeys.list.enumerated()), id: \.offset) { _, row in
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top) {
                                Text(row.keys).font(.callout.monospaced().bold()).frame(width: 190, alignment: .leading)
                                Text(row.what).font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                            VStack(alignment: .leading, spacing: 0) {
                                Text(row.keys).font(.callout.monospaced().bold())
                                Text(row.what).font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }.padding(.top, 4)
            } label: { Text(L("Every drawing key (press / while drawing to see them on screen)")).font(.callout) }
        }
    }

    // MARK: Zoom

    var zoomCard: some View {
        Card(L("Zoom"), symbol: "plus.magnifyingglass") {
            shortcutRow("zoom", L("Shortcut"))
            note(L("Takes a still picture of the screen and zooms in around the pointer: move the pointer to look around, scroll or ↑ ↓ to zoom, click to draw, right click or ⎋ to leave. ⌘C copies and ⌘S saves the view with your drawings."))
            FitPicker(L("Starting magnification"), selection: bind(\.zoom.initialLevel)) {
                ForEach(ZoomSettings.levels, id: \.self) { Text(String(format: "%g×", $0)).tag($0) }
            }
            Toggle(L("Animate zooming in and out"), isOn: bind(\.zoom.animate))
            if System.reduceMotion { note(L("Animations are off because Reduce Motion is on in Accessibility settings.")) }
            Toggle(L("Smooth the zoomed picture (off: sharp pixels)"), isOn: bind(\.zoom.smooth))
            FitPicker(L("Save as"), selection: bind(\.zoom.saveFormat), segmented: true) {
                ForEach(ZoomImageFormat.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle(L("Copy and save the whole screen at its real size (off: as zoomed)"), isOn: bind(\.zoom.saveActualSize))
            Toggle(L("Play the camera shutter sound when copying or saving"), isOn: bind(\.zoom.shutterSound))
            note(L("⇧⌘C and ⇧⌘S ask for an area first: drag it, and only that part is copied or saved (as shown on screen)."))
        }
    }

    // MARK: Break timer

    var breakCard: some View {
        let b = tool.settings.breakTimer
        return Card(L("Break timer"), symbol: "timer") {
            HStack {
                Button(tool.breakTimer.isRunning ? L("Show Break Timer") : L("Start Break")) { tool.perform("presenter.break") }
                if tool.breakTimer.isRunning { Button(L("End Break")) { tool.breakTimer.end() } }
                Spacer()
            }
            shortcutRow("break", L("Shortcut"))
            Stepper(Lf(L("Length: %d min"), b.minutes), value: bind(\.breakTimer.minutes), in: BreakSettings.minuteRange)
            note(L("While it shows: ↑ ↓ or ⌃ scroll add or remove a minute, ← → ten seconds, colour keys recolour it (⇧ for the background), ⎋ ends it. Switch to another app and it keeps counting; the menu bar menu brings it back."))
            Toggle(L("Count the time after zero"), isOn: bind(\.breakTimer.showElapsed))
            Toggle(L("Play a sound at zero"), isOn: bind(\.breakTimer.playSound))
            if b.playSound {
                HStack {
                    Text(b.soundFile.isEmpty ? L("Sound: Glass (built in)") : Lf(L("Sound: %@"), (b.soundFile as NSString).lastPathComponent)).font(.callout).lineLimit(1)
                    Spacer()
                    Button(L("Choose…")) { if let u = System.chooseFiles(title: L("Choose a sound"), types: [.audio], folders: false).first { tool.update { $0.breakTimer.soundFile = u.path } } }
                    if !b.soundFile.isEmpty { Button(L("Use Glass")) { tool.update { $0.breakTimer.soundFile = "" } } }
                }
                if !b.soundFile.isEmpty && !System.fileReadable(b.soundFile) {
                    Label(L("The chosen sound file can't be opened."), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
            Toggle(L("Start the screen saver when the break starts"), isOn: bind(\.breakTimer.screenSaverAtStart))
            note(L("macOS has no public way for apps to lock the Mac. The screen saver locks it when System Settings › Lock Screen asks for the password immediately."))
            LabeledSlider(title: L("Opacity (%)"), value: intBind(\.breakTimer.opacity), range: 10...100, step: 5)
            HStack(alignment: .top) {
                Text(L("Position")).font(.callout)
                Spacer()
                PositionGrid(selection: bind(\.breakTimer.position))
            }
            FitPicker(L("Background"), selection: bind(\.breakTimer.background)) {
                ForEach(BreakBackground.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if b.background == .image {
                HStack {
                    Text(b.imageFile.isEmpty ? L("No picture chosen") : (b.imageFile as NSString).lastPathComponent).font(.callout).lineLimit(1)
                    Spacer()
                    Button(L("Choose…")) { if let u = System.chooseFiles(title: L("Choose a picture"), types: [.image], folders: false).first { tool.update { $0.breakTimer.imageFile = u.path } } }
                }
                Toggle(L("Stretch the picture to the screen"), isOn: bind(\.breakTimer.scaleImage))
                if !b.imageFile.isEmpty && !System.fileReadable(b.imageFile) {
                    Label(L("The chosen background picture can't be opened."), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
            if b.background == .fadedDesktop { note(L("The faded desktop needs Screen Recording; without it a plain colour shows.")) }
            HexColorField(title: L("Timer colour"), hex: bind(\.breakTimer.textColor))
            HexColorField(title: L("Background colour"), hex: bind(\.breakTimer.backgroundColor))
        }
    }

    // MARK: Font and pointer

    var fontCard: some View {
        Card(L("Font"), symbol: "textformat") {
            note(L("Used for typed text and the break timer."))
            Picker(L("Font"), selection: bind(\.fontName)) {
                Text(L("System font")).tag("")
                ForEach(PresenterSettingsPage.families, id: \.self) { Text($0).tag($0) }
            }.frame(maxWidth: 360)
            Toggle(L("Bold"), isOn: bind(\.fontBold))
            Text("AaBbYyZz 0:00").font(Font(DrawCanvas.font(tool.settings.fontName, bold: tool.settings.fontBold, size: 28)))
                .accessibilityLabel(L("Font sample"))
        }
    }

    static let families: [String] = System.selfTest ? ["Helvetica Neue", "Menlo"] : NSFontManager.shared.availableFontFamilies

    var cursorCard: some View {
        Card(L("Pointer spotlight and halo"), symbol: "cursorarrow.rays") {
            note(L("The spotlight around the pointer, the halo, click rings and crosshairs are in Pointer Tools, so they work the same whether or not you present."))
            if let p = tool.pointerTool, p.partOn("highlighter") {
                WrapRow {
                    Toggle(L("Spotlight"), isOn: Binding(get: { p.spotlightOn }, set: { p.setSpotlight($0) }))
                    Toggle(L("Halo"), isOn: Binding(get: { p.haloOn }, set: { p.setHalo($0) }))
                    Toggle(L("Click highlighter"), isOn: Binding(get: { p.highlighterOn }, set: { p.setHighlighter($0) }))
                }
            }
            Button(L("Open Pointer Tools")) { tool.controller?.openSettings("pointer") }
        }
    }
}

/// A 3 × 3 grid of buttons to choose a position.
struct PositionGrid: View {
    @Binding var selection: GridPosition
    var body: some View {
        VStack(spacing: 3) {
            ForEach(0..<3) { row in
                HStack(spacing: 3) {
                    ForEach(0..<3) { col in
                        let p = GridPosition.allCases[row * 3 + col]
                        Button { selection = p } label: {
                            RoundedRectangle(cornerRadius: 3).fill(p == selection ? Color.accentColor : Color.secondary.opacity(0.25)).frame(width: 22, height: 15)
                        }.buttonStyle(.plain).accessibilityLabel(p.title)
                    }
                }
            }
        }
    }
}

/// A colour well bound to "#RRGGBB" (no opacity).
struct HexColorField: View {
    let title: String
    @Binding var hex: String
    var body: some View {
        ColorPicker(title, selection: Binding(get: { Color(nsColor: NSColor(hex: hex)) }, set: { c in
            hex = (NSColor(c).usingColorSpace(.sRGB) ?? .gray).hexString
        }), supportsOpacity: false)
    }
}

/// A picker with its label beside it, or above it when the page is too narrow for both on one line.
struct FitPicker<V: Hashable, Content: View>: View {
    let title: String
    let selection: Binding<V>
    var segmented = false
    @ViewBuilder let content: () -> Content

    init(_ title: String, selection: Binding<V>, segmented: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.selection = selection
        self.segmented = segmented
        self.content = content
    }

    @ViewBuilder func picker(hideLabel: Bool) -> some View {
        let p = Picker(title, selection: selection, content: content)
        if segmented {
            if hideLabel { p.pickerStyle(.segmented).labelsHidden().fixedSize() } else { p.pickerStyle(.segmented).fixedSize() }
        } else {
            if hideLabel { p.labelsHidden().fixedSize() } else { p.fixedSize() }
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            picker(hideLabel: false)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                picker(hideLabel: true)
            }
        }
    }
}
