import Foundation

/// Pointer Tools from the command line and links: `run pointer <action> [on|off|toggle]`.
public enum PointerCLI {
    public static let actions: [CLIAction] = [
        CLIAction("find", summary: L("spotlight the pointer once")),
        CLIAction("highlighter", arguments: "[on|off|toggle]", summary: L("click highlighter")),
        CLIAction("halo", arguments: "[on|off|toggle]", summary: L("halo around the pointer")),
        CLIAction("spotlight", arguments: "[on|off|toggle]", summary: L("darken everything but the pointer")),
        CLIAction("crosshairs", arguments: "[on|off|toggle]", summary: L("lines through the pointer")),
        CLIAction("wrap", arguments: "[on|off|toggle]", summary: L("pointer wrap at the screen edges")),
        CLIAction("jump", summary: L("show the display map")),
        CLIAction("status", summary: L("which pointer effects are on")),
    ]

    /// The switch actions: which way to turn (nil = toggle).
    public static func switchValue(_ args: [String]) throws -> Bool? {
        let words = AwakeCLI.normalise(args).filter { !$0.hasPrefix("--") }
        guard let w = words.first?.lowercased() else { return nil }
        switch w {
        case "on", "1", "true", "yes": return true
        case "off", "0", "false", "no": return false
        case "toggle": return nil
        default: throw AwakeCLI.Failure(Lf(L("Use on, off or toggle, not “%@”."), w))
        }
    }

    public static let switches: Set<String> = ["highlighter", "halo", "spotlight", "crosshairs", "wrap"]
}
