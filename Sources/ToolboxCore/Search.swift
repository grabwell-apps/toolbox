import Foundation

/// One searchable setting: where it lives and what it is called.
public struct SettingEntry: Hashable, Sendable, Identifiable {
    /// Anchor id on its page (the page scrolls to it and highlights it).
    public var id: String
    public var title: String
    /// Page id: "home", "general", "keyboard", "all-settings" or a tool id.
    public var page: String
    public var pageTitle: String
    public var symbol: String
    public var keywords: [String]
    public init(id: String, title: String, page: String, pageTitle: String, symbol: String, keywords: [String] = []) {
        self.id = id; self.title = title; self.page = page; self.pageTitle = pageTitle; self.symbol = symbol; self.keywords = keywords
    }
}

public enum SettingsSearch {
    /// Suggestions appear this long after the last key.
    public static let delay: TimeInterval = 0.5
    public static let suggestionCount = 5

    static func words(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Higher is better; nil = no match. Every query word must match: a word start in the title scores most, then
    /// a keyword or the page name, then anywhere inside, then letters in order (typos of missing letters).
    public static func score(_ query: String, _ e: SettingEntry) -> Int? {
        let q = words(query)
        guard !q.isEmpty else { return nil }
        let title = words(e.title), extra = words(e.keywords.joined(separator: " ") + " " + e.pageTitle)
        let flatTitle = title.joined(separator: " ")
        var total = 0
        for w in q {
            if title.contains(where: { $0.hasPrefix(w) }) { total += 10 }
            else if extra.contains(where: { $0.hasPrefix(w) }) { total += 6 }
            else if flatTitle.contains(w) { total += 4 }
            else if w.count >= 3, isSubsequence(w, of: flatTitle) { total += 1 }
            else { return nil }
        }
        if title.first?.hasPrefix(q[0]) == true { total += 3 }
        return total
    }

    static func isSubsequence(_ a: String, of b: String) -> Bool {
        var it = b.makeIterator()
        for ch in a { while true { guard let n = it.next() else { return false }; if n == ch { break } } }
        return true
    }

    public static func search(_ query: String, in entries: [SettingEntry], limit: Int? = nil) -> [SettingEntry] {
        let scored = entries.compactMap { e in score(query, e).map { (e, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title < $1.0.title }.map(\.0)
        return limit.map { Array(scored.prefix($0)) } ?? scored
    }

    /// Results grouped by page, pages in order of their best result.
    public static func grouped(_ results: [SettingEntry]) -> [(page: String, title: String, entries: [SettingEntry])] {
        var order: [String] = []
        var map: [String: [SettingEntry]] = [:]
        for r in results {
            if map[r.page] == nil { order.append(r.page) }
            map[r.page, default: []].append(r)
        }
        return order.map { ($0, map[$0]!.first!.pageTitle, map[$0]!) }
    }
}

/// A page of the built-in help.
public struct HelpTopic: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var body: String
    public var symbol: String
    public init(id: String, title: String, body: String, symbol: String) { self.id = id; self.title = title; self.body = body; self.symbol = symbol }

    public func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        return q.split(separator: " ").allSatisfy { w in
            title.range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                || body.range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

public enum HelpTopics {
    public static func all(appName: String, cliName: String, scheme: String) -> [HelpTopic] {
        var out = [
            HelpTopic(id: "start", title: L("Getting started"), body: Lf(L("""
            %@ lives in the menu bar: click its icon for quick access to your tools, or ⌥-click it for the full menu. \
            Settings has a page for every tool. Switch tools on or off on Home; changes apply at once, nothing needs a \
            restart.

            If you hide the menu bar icon, open the app again from Finder, Launchpad or Spotlight: Settings opens, and \
            General › Menu bar and Dock icon brings the icon back.
            """), appName), symbol: "sparkles"),
            HelpTopic(id: "permissions", title: L("Permissions"), body: L("""
            Some tools need a macOS permission. Nothing is asked until you switch on a tool that needs it. General › \
            Permissions lists each one with its status, the tools that need it, and a Grant… button that opens the exact \
            page of System Settings. After granting, some permissions only take effect when the app is relaunched; the \
            card offers Relaunch.

            Full Disk Access lets search, disk and cleaning tools see every folder. They read names and sizes only. If you \
            prefer not to grant it, pick the folders the tools may read instead.

            Local Network has no status macOS can report: macOS asks the first time the network scanner runs.
            """), symbol: "lock.shield"),
            HelpTopic(id: "backup", title: L("Backups and moving to another Mac"), body: L("""
            General › Back up & restore saves every setting, layout, workspace, template and preset in one file. Choose \
            a folder in iCloud Drive to have it on every Mac. The newest 10 backups are kept, plus any younger than \
            60 days. Export… and Import… do the same with a file you choose; double-clicking an exported file opens Import.
            """), symbol: "externaldrive.badge.timemachine"),
            HelpTopic(id: "cli", title: L("Command line"), body: Lf(L("""
            Install the command-line tool from General › Command line. Then, in Terminal:

              %@ list
              %@ enable awake
              %@ set app.updateSchedule weekly

            The running app applies changes at once. `%@ help` lists every command; add --json for output scripts can read.
            """), cliName, cliName, cliName, cliName), symbol: "terminal"),
            HelpTopic(id: "url", title: L("Links, scripts and Shortcuts"), body: Lf(L("""
            Other apps, scripts and the Shortcuts app (with its Open URL action) can control the app through links:

              %@://settings/general
              %@://enable/awake
              %@://run/<tool>/<action>

            Each tool's page lists the actions it offers.
            """), scheme, scheme, scheme), symbol: "link"),
            HelpTopic(id: "workspaces-links", title: L("Workspaces from links and scripts"), body: Lf(L("""
            Every Workspaces action works from a link, the command line and the Shortcuts app. Links take the form \
            %@://run/workspaces/<action>?<option>=<value>; in Terminal, %@ run workspaces <action> <option>=<value>.

            """), scheme, cliName) + WorkspacesCLI.actions.map { a in
                "  " + a.name + (a.arguments.isEmpty ? "" : " " + a.arguments) + "\n    " + a.summary
            }.joined(separator: "\n") + "\n\n" + Lf(L("""
            Examples:

              %@://run/workspaces/save?replace=yes
              %@://run/workspaces/save?app=com.apple.Safari
              %@://run/workspaces/restore
              %@://run/workspaces/launch?name=Writing

            Storing asks before replacing what is stored unless replace=yes is given (or asking is switched off).
            """), scheme, scheme, scheme, scheme), symbol: "link"),
            HelpTopic(id: "privacy", title: L("Privacy"), body: L("""
            Nothing leaves your Mac. There are no analytics and no error reports are sent. The update check asks GitHub \
            for the list of releases and sends nothing but what any web request sends. Bug reports are files you look at \
            and send yourself.
            """), symbol: "hand.raised"),
            HelpTopic(id: "troubleshooting", title: L("Logs and problems"), body: L("""
            The app keeps a small log on your Mac (General › Logs and bug report). Switch on Detailed logging to record \
            more while you reproduce a problem. Create bug report makes a zip of the logs and settings (no personal files) \
            that you can attach to a GitHub issue. If the app crashed, the next start offers to report it.
            """), symbol: "ladybug"),
            HelpTopic(id: "filetools-rename", title: L("Batch rename: search, tokens and counters"), body: L("""
            Batch rename shows every new name before anything changes; nothing happens until you press Apply. Undo Last \
            Rename (in the Apply menu, the File Tools menu or Settings) puts the last batch back, and the last 20 batches \
            are kept. A taken name gets a number (“Photo 2”) unless you choose to skip it.

            Regular expressions use the ICU syntax macOS uses: . any character, \\d a digit, \\s a space, * + ? repeat, \
            ( ) capture a group you can use as $1, $2… in Replace with, ^ and $ the start and end. $$ writes a dollar sign.

            Counters: ${start=1,increment=1,padding=3} numbers the items that match, in list order (001, 002…). \
            Random values, when switched on: ${rstringalnum=8}, ${rstringalpha=8}, ${rstringdigit=8}, ${ruuidv4}.

            Dates come from the date you choose (created, modified or last opened): $YYYY $YY $MMMM $MMM $MM $M $DDDD $DDD \
            $DD $D $hh $h $mm $m $ss $s $fff. Photos add camera details such as $CAMERA_MAKE, $CAMERA_MODEL, $ISO and the \
            date taken ($TAKEN_YYYY…). A detail a file doesn't have leaves the token as it is, so you can see it.

            Edit as Text puts one name per line: change them in the text box, keeping one line per item.
            """), symbol: "pencil.and.list.clipboard"),
        ]
        for t in ToolCatalog.all {
            let tips = t.tips.isEmpty ? "" : "\n\n" + t.tips.map { "• " + $0 }.joined(separator: "\n")
            let state = t.isBuilt ? "" : "\n\n" + L("This tool arrives in a later version.")
            let perms = t.permissions.isEmpty ? "" : "\n\n" + L("Needs:") + " " + t.permissions.map(\.title).joined(separator: ", ") + "."
            out.append(HelpTopic(id: t.id, title: t.name, body: t.intro + tips + perms + state, symbol: t.symbol))
        }
        return out
    }
}
