import AppKit
import Carbon.HIToolbox
import SwiftUI
import ToolboxCore

/// A global shortcut. Carbon hot keys need no permission and arrive while another app is in front.
final class HotKey {
    private var ref: EventHotKeyRef?
    private let action: () -> Void
    /// Runs when the shortcut's key is let go (draw while a key is held).
    var onRelease: (() -> Void)?
    private static var all: [UInt32: HotKey] = [:]
    private static var nextID: UInt32 = 1
    private let id: UInt32

    enum Problem: Equatable {
        case taken, failed
        var message: String {
            self == .taken ? L("Another app already uses this shortcut, so it can't be registered.")
                : L("macOS refused this shortcut, so it can't be registered.")
        }
    }
    enum Result { case registered(HotKey), failed(Problem) }

    init(action: @escaping () -> Void) {
        self.action = action
        id = HotKey.nextID
        HotKey.nextID += 1
        HotKey.all[id] = self
        HotKey.installHandler()
    }

    func register(_ sc: Shortcut) -> Problem? {
        unregister()
        let hkID = EventHotKeyID(signature: OSType(0x4757_5442) /* 'GWTB' */, id: id)
        let status = RegisterEventHotKey(UInt32(sc.keyCode), HotKey.carbonModifiers(sc.modifiers), hkID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr { return nil }
        ref = nil
        return status == eventHotKeyExistsErr ? .taken : .failed
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }

    func dispose() {
        unregister()
        HotKey.all[id] = nil
    }

    /// Runs the action (the self-test presses keys this way).
    func fire() { action() }
    /// Lets the key go (self-test).
    func fireRelease() { onRelease?() }

    static func carbonModifiers(_ m: UInt) -> UInt32 {
        var c: UInt32 = 0
        if m & Shortcut.command != 0 { c |= UInt32(cmdKey) }
        if m & Shortcut.option != 0 { c |= UInt32(optionKey) }
        if m & Shortcut.shift != 0 { c |= UInt32(shiftKey) }
        if m & Shortcut.control != 0 { c |= UInt32(controlKey) }
        return c
    }

    private static var installed = false
    private static func installHandler() {
        guard !installed, !System.selfTest else { return }
        installed = true
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            if let target = HotKey.all[hk.id] {
                DispatchQueue.main.async { if released { target.onRelease?() } else { target.action() } }
            }
            return noErr
        }, 2, &specs, nil, nil)
    }
}

/// Registers every command's shortcut and remembers which ones failed (the shortcut field shows why).
final class HotKeyCenter {
    private(set) var keys: [String: HotKey] = [:]
    private(set) var failures: [String: HotKey.Problem] = [:]

    func apply(_ commands: [ShortcutCommand], settings: AppSettings, perform: @escaping (String) -> Void, release: ((String) -> Void)? = nil) {
        for k in keys.values { k.dispose() }
        keys = [:]
        failures = [:]
        for c in commands {
            guard let sc = c.current(in: settings) else { continue }
            switch System.registerHotKey(sc, action: { perform(c.id) }) {
            case .registered(let hk):
                if let release { hk.onRelease = { release(c.id) } }
                keys[c.id] = hk
            case .failed(let p): failures[c.id] = p
            }
        }
    }
}

/// Reads macOS's own shortcuts (System Settings › Keyboard › Keyboard Shortcuts); falls back to the built-in list.
enum SystemShortcuts {
    static func reserved() -> [ReservedShortcut] {
        let grabwell = ReservedShortcuts.builtIn.filter { $0.owner != "macOS" }
        guard !System.selfTest,
              let d = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") else {
            return ReservedShortcuts.builtIn
        }
        let read = ReservedShortcuts.fromSymbolicHotKeys(d)
        return read.isEmpty ? ReservedShortcuts.builtIn : read + grabwell
    }

    /// The key's label on the user's keyboard layout.
    static func label(for event: NSEvent) -> String {
        let named = ReservedShortcuts.keyName(event.keyCode)
        if !named.hasPrefix("#") { return named }
        return (event.charactersIgnoringModifiers ?? "?").uppercased()
    }
}

// MARK: Shortcut field

/// Shows a command's shortcut or "Record shortcut"; clicking opens the recording sheet. Used on every tool page.
struct ShortcutField: View {
    @ObservedObject var model: AppModel
    let command: ShortcutCommand
    @State private var recording = false

    var body: some View {
        let current = command.current(in: model.settings)
        VStack(alignment: .leading, spacing: 2) {
            Button { recording = true } label: {
                Text(current?.display ?? L("Record shortcut"))
                    .font(current == nil ? .body : .body.monospaced())
                    .frame(minWidth: 110)
            }
            .accessibilityLabel(Lf(L("Shortcut for %@"), command.title))
            if let problem = model.hotKeyProblem(command.id) {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            } else if let sc = current, let clash = model.clash(for: sc, command: command) {
                Label(clash, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
        .sheet(isPresented: $recording) {
            ShortcutRecorderSheet(model: model, command: command, close: { recording = false })
        }
    }
}

/// The recording sheet: press keys, then Save, Cancel, Reset to default or Clear. At least 498×220, fixed.
struct ShortcutRecorderSheet: View {
    @ObservedObject var model: AppModel
    let command: ShortcutCommand
    let close: () -> Void
    @State var captured: Shortcut?

    var body: some View {
        let issues = captured?.issues ?? []
        let clash = captured.flatMap { model.clash(for: $0, command: command) }
        VStack(alignment: .leading, spacing: 12) {
            Text(command.title).font(.headline)
            Text(L("Press the keys you want to use. It needs ⌘, ⌃ or ⌥.")).font(.callout).foregroundStyle(.secondary)
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08))
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4]))
                Text(captured?.display ?? command.current(in: model.settings)?.display ?? L("Waiting for keys…"))
                    .font(.title2.monospaced())
                KeyCatcher { captured = $0 }.frame(width: 1, height: 1).opacity(0)
            }
            .frame(height: 54)
            ForEach(issues, id: \.message) { i in
                Label(i.message, systemImage: i.isError ? "xmark.octagon" : "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(i.isError ? .red : .orange)
            }
            if let clash { Label(clash, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            Spacer(minLength: 0)
            HStack {
                Button(L("Reset to default")) { model.resetShortcut(command); close() }
                    .disabled(command.defaultShortcut == nil && command.current(in: model.settings) == nil)
                Button(L("Clear")) { model.setShortcut(nil, for: command); close() }
                Spacer()
                Button(L("Cancel"), role: .cancel) { close() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) { model.setShortcut(captured, for: command); close() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(captured == nil || issues.contains { $0.isError })
            }
        }
        .padding(20)
        .frame(width: 498, height: 220)
    }
}

/// Catches the next key press with its modifiers (Escape alone is left to Cancel).
struct KeyCatcher: NSViewRepresentable {
    let onKey: (Shortcut) -> Void
    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.onKey = onKey
        DispatchQueue.main.async { v.window?.makeFirstResponder(v) }
        return v
    }
    func updateNSView(_ v: CatcherView, context: Context) { v.onKey = onKey }

    final class CatcherView: NSView {
        var onKey: ((Shortcut) -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with e: NSEvent) {
            let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue & Shortcut.mask
            if e.keyCode == 53 && mods == 0 { super.keyDown(with: e); return }
            onKey?(Shortcut(keyCode: e.keyCode, modifiers: mods, keyLabel: SystemShortcuts.label(for: e)))
        }
        override func performKeyEquivalent(with e: NSEvent) -> Bool {
            guard window?.firstResponder === self, e.type == .keyDown else { return false }
            keyDown(with: e)
            return true
        }
    }
}
