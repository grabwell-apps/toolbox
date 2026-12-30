import Foundation

/// Window Zones from the command line: `grabwell-toolbox run zones <action> …`. Reading and changing layouts works
/// on the layouts file directly (the running app watches it and applies changes at once); opening the editor needs
/// the app running.
public enum ZonesCLI {
    public struct Result: Equatable {
        public var output: String
        public var code: Int32
        /// The library changed and must be saved.
        public var changed: Bool
    }

    public static let actions: [CLIAction] = [
        CLIAction("editor", summary: L("Open or close the layout editor")),
        CLIAction("displays", summary: L("List displays: number, name, resolution, usable area, layout")),
        CLIAction("layouts", summary: L("List templates and custom layouts with a small preview")),
        CLIAction("active", arguments: "[--display N]", summary: L("Show the layout a display uses")),
        CLIAction("apply", arguments: "<layout> [--display N | --all]", summary: L("Apply a layout to the display under the pointer, one display or all")),
        CLIAction("keys", summary: L("List layout shortcut keys 0–9")),
        CLIAction("set-key", arguments: "<0-9> <layout>", summary: L("Give a custom layout a shortcut key")),
        CLIAction("remove-key", arguments: "<0-9>", summary: L("Remove a layout shortcut key")),
        CLIAction("pin", summary: L("Pin a copy of the front window on top (or unpin it)")),
        CLIAction("settings", summary: L("Open the Window Zones settings")),
        CLIAction("probe", arguments: "<x> <y>", summary: L("Write what macOS reports about the window at a point to the app log (diagnostics)")),
    ]

    /// Actions handled by the running app (they show something on screen).
    public static let appActions: Set<String> = ["editor", "pin", "settings", "probe"]

    static func ok(_ s: String, changed: Bool = false) -> Result { Result(output: s, code: 0, changed: changed) }
    static func fail(_ s: String) -> Result { Result(output: s, code: 1, changed: false) }

    /// Runs a reading or changing action. `pointerDisplay` is the display `apply` uses without --display.
    public static func run(_ action: String, _ args: [String], library lib: inout ZoneLibrary, displays: [DisplayInfo],
                           spanning: Bool, pointerDisplay: DisplayInfo?) -> Result {
        // Options: --display N / --display=N, --all.
        var rest: [String] = []
        var displayNumber: String?
        var all = false
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--all" || a == "all=true" { all = true }
            else if a == "--display", i + 1 < args.count { displayNumber = args[i + 1]; i += 1 }
            else if a.hasPrefix("--display=") { displayNumber = String(a.dropFirst(10)) }
            else if a.hasPrefix("display=") { displayNumber = String(a.dropFirst(8)) }
            else { rest.append(a.hasPrefix("arg") && a.contains("=") ? String(a.split(separator: "=", maxSplits: 1)[1]) : a) }
            i += 1
        }
        if all && displayNumber != nil { return fail(L("Use either --display or --all, not both.")) }
        if displays.isEmpty && ["displays", "active", "apply"].contains(action) {
            return fail(L("The list of displays couldn't be read in time. Try again."))
        }
        func display() -> Result? {
            guard let n = displayNumber else { return nil }
            guard let v = Int(n), displays.contains(where: { $0.number == v }) else {
                return fail(Lf(L("There is no display %@. Displays are numbered 1 to %d."), n, displays.count))
            }
            return nil
        }
        func target() -> DisplayInfo? {
            if let n = displayNumber.flatMap(Int.init) { return displays.first { $0.number == n } }
            return pointerDisplay ?? displays.first
        }

        switch action {
        case "displays":
            var lines: [String] = []
            for d in displays {
                let px = d.pixelSize
                let l = lib.layout(for: d, spanning: spanning)
                lines.append(Lf(L("%d  %@  %d×%d pixels (%d%%)  usable %d×%d at %d,%d  layout: %@"),
                                    d.number, d.name, px.w, px.h, d.scalePercent, Int(d.visibleFrame.width), Int(d.visibleFrame.height),
                                    Int(d.visibleFrame.minX), Int(d.visibleFrame.minY), l.displayName))
            }
            if spanning { lines.append(L("Zones span all displays (one combined layout).")) }
            return ok(lines.joined(separator: "\n"))

        case "layouts":
            var lines: [String] = [L("Templates:")]
            for t in lib.templates {
                lines.append("  \(t.displayName)" + (t.isBlank ? "" : Lf(L("  (%d zones)"), t.zoneCount)))
                if !t.isBlank { lines += ZoneLibrary.textPreview(t).map { "    " + $0 } }
            }
            lines.append(L("Custom layouts:"))
            if lib.custom.isEmpty { lines.append("  " + L("none yet")) }
            for c in lib.custom {
                let key = c.quickKey.map { Lf(L("  key %d"), $0) } ?? ""
                lines.append("  \(c.name)  (\(c.type == .grid ? L("grid") : L("canvas")), \(c.zones.count) \(L("zones")))\(key)")
                lines += ZoneLibrary.textPreview(c).map { "    " + $0 }
            }
            return ok(lines.joined(separator: "\n"))

        case "active":
            if let bad = display() { return bad }
            guard let d = target() else { return fail(L("No display found.")) }
            return ok(Lf(L("Display %d (%@): %@"), d.number, d.name, lib.layout(for: d, spanning: spanning).displayName))

        case "apply":
            guard let name = rest.first else { return fail(L("Name the layout to apply, e.g. `apply \"Priority Grid\" --all`.")) }
            guard let l = lib.find(rest.joined(separator: " ")) ?? lib.find(name) else {
                return fail(Lf(L("There is no layout called “%@”. Templates: %@."), rest.joined(separator: " "),
                                   lib.templates.map(\.displayName).joined(separator: ", ")))
            }
            if let bad = display() { return bad }
            if spanning {
                lib.apply(l.id, to: ZoneLibrary.spanKey)
                return ok(Lf(L("%@ applied to all displays."), l.displayName), changed: true)
            }
            if all {
                for d in displays { lib.apply(l.id, to: d.key) }
                return ok(Lf(L("%@ applied to all displays."), l.displayName), changed: true)
            }
            guard let d = target() else { return fail(L("No display found.")) }
            lib.apply(l.id, to: d.key)
            return ok(Lf(L("%@ applied to display %d."), l.displayName, d.number), changed: true)

        case "keys":
            let keyed = lib.custom.filter { $0.quickKey != nil }.sorted { $0.quickKey! < $1.quickKey! }
            if keyed.isEmpty { return ok(L("No layout has a shortcut key.")) }
            return ok(keyed.map { "\($0.quickKey!)  \($0.name)" }.joined(separator: "\n"))

        case "set-key":
            guard rest.count >= 2, let k = Int(rest[0]) else { return fail(L("Usage: set-key <0-9> <layout>")) }
            let name = rest.dropFirst().joined(separator: " ")
            guard let l = lib.find(name) else { return fail(ZoneLibrary.KeyError.noLayout(name).localizedDescription) }
            do {
                try lib.setQuickKey(k, for: l.id)
                return ok(Lf(L("Key %d now applies %@."), k, l.displayName), changed: true)
            } catch { return fail(error.localizedDescription) }

        case "remove-key":
            guard let first = rest.first, let k = Int(first) else { return fail(ZoneLibrary.KeyError.outOfRange.localizedDescription) }
            do {
                try lib.removeQuickKey(k)
                return ok(Lf(L("Key %d removed."), k), changed: true)
            } catch { return fail(error.localizedDescription) }

        default:
            return fail(Lf(L("Window Zones has no action “%@”. `status zones` lists them."), action))
        }
    }
}
