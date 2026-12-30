import AppKit
import SwiftUI
import ToolboxCore

/// Pointer Tools' page below the tool's switch and part switches.
struct PointerSettingsPage: View {
    @ObservedObject var tool: PointerTool
    @ObservedObject var model: AppModel

    func bind<T>(_ kp: WritableKeyPath<PointerSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings[keyPath: kp] }, set: { v in tool.update { $0[keyPath: kp] = v } })
    }
    func intBind(_ kp: WritableKeyPath<PointerSettings, Int>) -> Binding<Double> {
        Binding(get: { Double(tool.settings[keyPath: kp]) }, set: { v in tool.update { $0[keyPath: kp] = Int(v.rounded()) } })
    }
    func command(_ id: String) -> ShortcutCommand? {
        tool.commands.first { $0.id == "pointer.\(id)" }
    }
    func shortcutRow(_ id: String, _ title: String) -> some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            if let c = command(id) { ShortcutField(model: model, command: c) }
        }
    }
    func partEnabled(_ p: String) -> Bool {
        guard let part = tool.descriptor.parts.first(where: { $0.id == p }) else { return false }
        return ToolStates.isPartEnabled(part, of: tool.descriptor, in: model.settings)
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
            findCard.greyed(!partEnabled("find")).anchor("pointer.find")
            highlighterCard.greyed(!partEnabled("highlighter")).anchor("pointer.highlighter")
            haloCard.greyed(!partEnabled("highlighter")).anchor("pointer.halo")
            crosshairsCard.greyed(!partEnabled("crosshairs")).anchor("pointer.crosshairs")
            jumpCard.greyed(!partEnabled("jump")).anchor("pointer.jump")
            wrapCard.greyed(!partEnabled("wrap")).anchor("pointer.wrap")
            glidingCard.greyed(!partEnabled("gliding")).anchor("pointer.gliding")
            limitsCard
        }
    }

    // MARK: Find My Pointer

    var findCard: some View {
        Card(L("Find My Pointer"), symbol: "scope") {
            Picker(L("Start it by"), selection: bind(\.find.activation)) {
                ForEach(FindActivation.allCases, id: \.self) { Text($0.title).tag($0) }
            }.fixedSize()
            if tool.settings.find.activation == .leftControlTwice || tool.settings.find.activation == .rightControlTwice {
                Toggle(L("Only while ⌘ is held as well"), isOn: bind(\.find.requireCommand))
                Text(L("The two presses must come within the double-click speed set in System Settings › Mouse."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if tool.settings.find.activation == .shake {
                LabeledSlider(title: L("Shake at least (points)"), value: intBind(\.find.shakeDistance), range: 200...4000, step: 100)
                LabeledSlider(title: L("Within (ms)"), value: intBind(\.find.shakeInterval), range: 300...3000, step: 100)
                LabeledSlider(title: L("Back and forth (higher = shake harder)"), value: intBind(\.find.shakeSensitivity), range: 150...1000, step: 50)
            }
            shortcutRow("find", L("Shortcut"))
            AlphaColorRow(title: L("Dimmed background"), hex: bind(\.find.backgroundColor))
            AlphaColorRow(title: L("Spotlight tint"), hex: bind(\.find.spotlightColor))
            LabeledSlider(title: L("Spotlight radius"), value: intBind(\.find.radius), range: 30...400, step: 10)
            LabeledSlider(title: L("Starts this many times bigger"), value: intBind(\.find.zoom), range: 1...20, step: 1)
            LabeledSlider(title: L("Animation (ms)"), value: intBind(\.find.animationMs), range: 0...2000, step: 50)
            if System.reduceMotion {
                Label(L("Animations are off because Reduce Motion is on in Accessibility settings."), systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
            Text(L("It goes away when you click, press a key, or about a second after the mouse stops."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(L("Not while a full-screen app (such as a game) is in front"), isOn: bind(\.find.skipFullScreen))
            AppListEditor(title: L("Not while these apps are in front"), apps: bind(\.find.excludedApps))
        }
    }

    // MARK: Highlighter

    var highlighterCard: some View {
        Card(L("Click highlighter"), symbol: "cursorarrow.click.2") {
            shortcutRow("highlighter", L("Turn on or off"))
            Toggle(Lf(L("On when %@ starts"), AppInfo.name), isOn: bind(\.highlighter.onAtStart))
            Picker(L("Style"), selection: bind(\.highlighter.style)) {
                ForEach(HighlightStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).fixedSize()
            AlphaColorRow(title: L("Left click"), hex: bind(\.highlighter.primaryColor))
            AlphaColorRow(title: L("Right click"), hex: bind(\.highlighter.secondaryColor))
            if let w = highlightWarning {
                Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if tool.settings.highlighter.style == .ripple {
                LabeledSlider(title: L("Ripple size"), value: intBind(\.highlighter.rippleSize), range: 10...300, step: 5)
                LabeledSlider(title: L("Ripple duration (ms)"), value: intBind(\.highlighter.rippleMs), range: 60...2000, step: 20)
                LabeledSlider(title: L("Intensity"), value: bind(\.highlighter.rippleIntensity), range: HighlighterSettings.rippleIntensityRange, step: 0.05, format: "%.2f")
                Toggle(L("Follow the pointer while the button is held"), isOn: bind(\.highlighter.followWhileHeld))
            } else {
                AlphaColorRow(title: L("Always around the pointer (fully clear = off)"), hex: bind(\.highlighter.alwaysColor))
                LabeledSlider(title: L("Radius"), value: intBind(\.highlighter.radius), range: 5...200, step: 1)
                LabeledSlider(title: L("Fade delay (ms)"), value: intBind(\.highlighter.fadeDelayMs), range: 0...3000, step: 50)
                LabeledSlider(title: L("Fade time (ms)"), value: intBind(\.highlighter.fadeMs), range: 0...3000, step: 50)
                Toggle(L("Follow the pointer while the button is held"), isOn: bind(\.highlighter.followWhileHeld))
            }
            Toggle(L("Show crosshairs briefly when a right click is released"), isOn: bind(\.highlighter.crosshairsOnRightRelease))
        }
    }

    /// Fully clear click colours draw nothing (or, in the Spotlight style, only the darkening): say so instead of
    /// quietly showing something else.
    var highlightWarning: String? {
        let h = tool.settings.highlighter
        let clear = [HexColor.alpha(h.primaryColor) == 0 ? L("left") : nil, HexColor.alpha(h.secondaryColor) == 0 ? L("right") : nil].compactMap { $0 }
        guard !clear.isEmpty else { return nil }
        let which = clear.joined(separator: " " + L("and") + " ")
        return h.style == .spotlight
            ? Lf(L("The %@ click colour is fully clear: those clicks only darken the screen around the pointer."), which)
            : Lf(L("The %@ click colour is fully clear: those clicks show nothing."), which)
    }

    // MARK: Halo and spotlight

    var haloCard: some View {
        Card(L("Pointer halo and spotlight"), symbol: "circle.dashed") {
            shortcutRow("halo", L("Halo on or off"))
            Picker(L("Shape"), selection: bind(\.halo.shape)) { ForEach(HaloShape.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            LabeledSlider(title: L("Size"), value: intBind(\.halo.size), range: 20...300, step: 2)
            HexColorRow(title: L("Colour"), hex: bind(\.halo.color))
            LabeledSlider(title: L("Opacity"), value: bind(\.halo.opacity), range: 0.05...1, step: 0.05, format: "%.2f")
            Picker(L("Border"), selection: bind(\.halo.border)) { ForEach(BorderStyle.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            if tool.settings.halo.border != .none {
                HexColorRow(title: L("Border colour"), hex: bind(\.halo.borderColor))
                LabeledSlider(title: L("Border width"), value: intBind(\.halo.borderWidth), range: 1...12, step: 1)
            }
            Toggle(L("Glow"), isOn: bind(\.halo.glow))
            Toggle(L("Pulse when clicking"), isOn: bind(\.halo.pulseOnClick))
            Toggle(L("Show only when clicking"), isOn: bind(\.halo.onlyOnClick))
            Stepper(tool.settings.halo.hideWhenIdle == 0 ? L("Stays while the mouse is still")
                                                         : Lf(L("Hides after %d s without movement"), tool.settings.halo.hideWhenIdle),
                    value: bind(\.halo.hideWhenIdle), in: 0...60)
            Toggle(Lf(L("On when %@ starts"), AppInfo.name), isOn: bind(\.halo.onAtStart))
            Divider()
            shortcutRow("spotlight", L("Spotlight on or off"))
            Picker(L("Spotlight shape"), selection: bind(\.spotlight.shape)) {
                ForEach([HaloShape.circle, .square], id: \.self) { Text($0.title).tag($0) }
            }.fixedSize()
            LabeledSlider(title: L("Spotlight size"), value: intBind(\.spotlight.size), range: 40...600, step: 10)
            LabeledSlider(title: L("Darken the rest"), value: bind(\.spotlight.dim), range: 0.1...0.95, step: 0.05, format: "%.2f")
            Text(L("While the halo or spotlight is on, ⌃= and ⌃- make it bigger or smaller."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Crosshairs

    var crosshairsCard: some View {
        Card(L("Crosshairs"), symbol: "plus.viewfinder") {
            shortcutRow("crosshairs", L("Turn on or off"))
            Toggle(Lf(L("On when %@ starts"), AppInfo.name), isOn: bind(\.crosshairs.onAtStart))
            Picker(L("Lines"), selection: bind(\.crosshairs.orientation)) { ForEach(LineOrientation.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            HexColorRow(title: L("Colour"), hex: bind(\.crosshairs.color))
            LabeledSlider(title: L("Opacity"), value: bind(\.crosshairs.opacity), range: 0.05...1, step: 0.05, format: "%.2f")
            LabeledSlider(title: L("Gap around the pointer"), value: intBind(\.crosshairs.gap), range: 0...200, step: 1)
            LabeledSlider(title: L("Thickness"), value: intBind(\.crosshairs.thickness), range: 1...50, step: 1)
            HexColorRow(title: L("Border colour"), hex: bind(\.crosshairs.borderColor))
            LabeledSlider(title: L("Border size"), value: intBind(\.crosshairs.borderSize), range: 0...10, step: 1)
            Toggle(L("Fixed length"), isOn: bind(\.crosshairs.fixedLength))
            if tool.settings.crosshairs.fixedLength {
                LabeledSlider(title: L("Length"), value: intBind(\.crosshairs.length), range: 20...2000, step: 10)
            }
        }
    }

    // MARK: Jump

    var jumpCard: some View {
        Card(L("Pointer Jump"), symbol: "rectangle.3.group") {
            shortcutRow("jump", L("Show the display map"))
            Text(L("Click a spot to move the pointer there. 1–9, ← →, Home/End and P (the main display) jump to the centre of that display. Esc, a right-click or clicking elsewhere closes."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Stepper(Lf(L("Largest width %d"), tool.settings.jump.maxWidth), value: bind(\.jump.maxWidth), in: JumpSettings.minSize.w...4000, step: 40)
                Stepper(Lf(L("height %d"), tool.settings.jump.maxHeight), value: bind(\.jump.maxHeight), in: JumpSettings.minSize.h...3000, step: 40)
            }
            Picker(L("Look"), selection: bind(\.jump.style)) { ForEach(JumpStyle.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).fixedSize()
            JumpSample(look: tool.settings.jump.look)
            if tool.settings.jump.style != .custom {
                Button(L("Copy to Custom")) { tool.update { $0.jump.custom = $0.jump.look; $0.jump.style = .custom } }
                Text(L("Makes this look the starting point of your own; the look you had in Custom is replaced."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                HexColorRow(title: L("Background top"), hex: bind(\.jump.custom.backgroundTop))
                HexColorRow(title: L("Background bottom"), hex: bind(\.jump.custom.backgroundBottom))
                HexColorRow(title: L("Border colour"), hex: bind(\.jump.custom.borderColor))
                Stepper(Lf(L("Border %d"), tool.settings.jump.custom.borderWidth), value: bind(\.jump.custom.borderWidth), in: 0...12)
                Stepper(Lf(L("Border depth %d"), tool.settings.jump.custom.border3D), value: bind(\.jump.custom.border3D), in: 0...6)
                Stepper(Lf(L("Padding %d"), tool.settings.jump.custom.padding), value: bind(\.jump.custom.padding), in: 0...40)
                HexColorRow(title: L("Bezel colour"), hex: bind(\.jump.custom.bezelColor))
                Stepper(Lf(L("Bezel %d"), tool.settings.jump.custom.bezelWidth), value: bind(\.jump.custom.bezelWidth), in: 0...20)
                Stepper(Lf(L("Bezel depth %d"), tool.settings.jump.custom.bezel3D), value: bind(\.jump.custom.bezel3D), in: 0...6)
                Stepper(Lf(L("Space between screens %d"), tool.settings.jump.custom.spacing), value: bind(\.jump.custom.spacing), in: 0...40)
                HexColorRow(title: L("Screen colour"), hex: bind(\.jump.custom.screenColor))
            }
            if model.status(.screenRecording) != .granted {
                Label(L("With Screen Recording allowed, the map shows what's on each display; without it, numbered screens."), systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Wrap

    var wrapCard: some View {
        Card(L("Pointer Wrap"), symbol: "arrow.left.and.right.square") {
            shortcutRow("wrap", L("Turn on or off"))
            Toggle(Lf(L("On when %@ starts"), AppInfo.name), isOn: bind(\.wrap.onAtStart))
            Picker(L("Edges"), selection: bind(\.wrap.orientation)) {
                Text(L("All edges")).tag(LineOrientation.both)
                Text(L("Top and bottom only")).tag(LineOrientation.vertical)
                Text(L("Left and right only")).tag(LineOrientation.horizontal)
            }.fixedSize()
            Picker(L("When"), selection: bind(\.wrap.activation)) { ForEach(WrapActivation.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            Toggle(L("Not while dragging"), isOn: bind(\.wrap.offWhileDragging))
            Toggle(L("Not with only one display"), isOn: bind(\.wrap.offWithOneDisplay))
            Toggle(L("Not while a full-screen app is in front"), isOn: bind(\.wrap.offFullScreen))
            Text(L("With several displays, only the outer edges of the whole desktop wrap."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Gliding

    var glidingCard: some View {
        Card(L("Gliding cursor"), symbol: "arrow.up.and.down.and.arrow.left.and.right") {
            Text(L("For clicking with a single switch or key: 1st press a line sweeps across from the left edge, 2nd slows it, 3rd fixes it and a second line sweeps down, 4th slows it, 5th clicks where they cross. A line that reaches the far edge starts again at full speed. Esc stops it (crosshairs off); the crosshairs shortcut stops it and leaves the crosshairs on. Clicking doesn't stop it."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            shortcutRow("gliding", L("Next step"))
            LabeledSlider(title: L("Speed"), value: intBind(\.gliding.speed), range: 1...100, step: 1)
            LabeledSlider(title: L("Slow speed"), value: intBind(\.gliding.slowSpeed), range: 1...100, step: 1)
            HexColorRow(title: L("Line colour"), hex: bind(\.gliding.color))
            if model.status(.accessibility) != .granted {
                Label(L("Clicking needs Accessibility (General › Permissions)."), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    var limitsCard: some View {
        Card(L("What macOS allows"), symbol: "info.circle") {
            Text(L("Pressing ⌃ twice and pressing a key to close Find My Pointer need Input Monitoring. Clicks, movement and the overlays need no permission."))
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            Text(L("Hiding the pointer while another app is in front isn't possible with public macOS features, so it isn't offered. macOS's own “Shake mouse pointer to locate” (Accessibility › Display › Pointer) makes the pointer bigger."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L("Reset Settings…")) {
                    if System.ask("pointer-reset", title: L("Reset Pointer Tools settings?"), text: L("Shortcuts stay."), buttons: [L("Reset"), L("Cancel")]) == 0 { tool.resetSettings() }
                }
            }
        }
    }
}

/// A slider with its title and value.
struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var format = "%.0f"
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Slider(value: $value, in: range, step: step).frame(width: 200)
                Text(String(format: format, value)).font(.callout.monospacedDigit()).frame(width: 48, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout)
                HStack {
                    Slider(value: $value, in: range, step: step)
                    Text(String(format: format, value)).font(.callout.monospacedDigit()).frame(width: 48, alignment: .trailing)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A colour well with opacity, bound to "#RRGGBBAA".
struct AlphaColorRow: View {
    let title: String
    @Binding var hex: String
    var body: some View {
        ColorPicker(title, selection: Binding(get: { Color(nsColor: NSColor(hex: hex)) }, set: { c in
            let n = NSColor(c).usingColorSpace(.sRGB) ?? .gray
            hex = HexColor.with(n.hexString, alpha: Double(n.alphaComponent))
        }), supportsOpacity: true)
    }
}

/// A small live picture of the jump map's look (two screens side by side), as the settings stand.
struct JumpSample: View {
    let look: JumpLook
    var body: some View {
        let pad = CGFloat(min(look.padding, 16) + min(look.borderWidth, 6)), gap = CGFloat(min(look.spacing, 16)) / 2
        HStack(spacing: gap * 2) {
            screen("1").frame(width: 96, height: 60)
            screen("2").frame(width: 72, height: 60)
        }
        .padding(pad)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(LinearGradient(colors: [Color(nsColor: NSColor(hex: look.backgroundTop)), Color(nsColor: NSColor(hex: look.backgroundBottom))],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: NSColor(hex: look.borderColor)), lineWidth: CGFloat(min(look.borderWidth, 6))))
                .shadow(color: .black.opacity(look.border3D > 0 ? 0.35 : 0), radius: CGFloat(look.border3D) * 2)
        )
        .accessibilityLabel(L("Sample of the display map"))
    }

    func screen(_ n: String) -> some View {
        ZStack {
            Rectangle().fill(Color(nsColor: NSColor(hex: look.screenColor)))
            Text(n).font(.headline).foregroundStyle(.white.opacity(0.85))
        }
        .overlay(Rectangle().strokeBorder(Color(nsColor: NSColor(hex: look.bezelColor)), lineWidth: CGFloat(min(look.bezelWidth, 8))))
        .shadow(color: .black.opacity(look.bezel3D > 0 ? 0.4 : 0), radius: CGFloat(look.bezel3D) * 2)
    }
}
