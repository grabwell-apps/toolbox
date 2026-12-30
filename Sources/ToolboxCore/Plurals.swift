import Foundation

/// `String(format:)` for user-facing text: a count of one takes the singular ("1 item", not "1 items"; BUG 51).
public func Lf(_ format: String, _ args: CVarArg...) -> String { singularCounts(String(format: format, arguments: args)) }

/// "1 items" → "1 item" for the nouns the app counts (English text; a translation brings its own plural rules).
public func singularCounts(_ s: String) -> String {
    guard s.contains("1 ") else { return s }
    let ns = s as NSString
    var out = s
    for m in countNounPattern.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
        let noun = ns.substring(with: m.range(at: 1))
        guard let one = countNouns[noun] else { continue }
        out = (out as NSString).replacingCharacters(in: m.range(at: 1), with: one)
    }
    return out
}

private let countNouns: [String: String] = [
    "items": "item", "files": "file", "folders": "folder", "apps": "app", "windows": "window", "seconds": "second",
    "minutes": "minute", "hours": "hour", "days": "day", "weeks": "week", "changes": "change", "rows": "row",
    "presets": "preset", "names": "name", "groups": "group", "entries": "entry", "times": "time", "processes": "process",
    "pixels": "pixel", "lines": "line", "duplicates": "duplicate", "bookmarks": "bookmark", "spaces": "space",
    "servers": "server", "results": "result", "matches": "match", "copies": "copy", "workspaces": "workspace",
    "zones": "zone", "displays": "display", "errors": "error", "pictures": "picture", "layouts": "layout",
    "shortcuts": "shortcut", "tasks": "task", "keys": "key", "patterns": "pattern", "pages": "page",
    "characters": "character", "words": "word", "devices": "device", "hosts": "host", "ports": "port",
    "warnings": "warning", "tabs": "tab", "images": "image", "documents": "document", "photos": "photo",
    "videos": "video", "volumes": "volume", "users": "user", "rules": "rule", "actions": "action", "steps": "step",
    "fonts": "font", "extensions": "extension", "services": "service", "agents": "agent", "daemons": "daemon",
    "locations": "location", "paths": "path", "addresses": "address", "connections": "connection",
]
// A "1" that is a whole number of its own (not part of 21 or 1.5), then a space and a word.
private let countNounPattern = try! NSRegularExpression(pattern: "(?<![\\d.,])1 ([a-z]+)\\b")
