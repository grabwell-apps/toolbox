import Foundation

/// The six groups of the Settings sidebar.
public enum ToolGroup: String, CaseIterable, Codable, Sendable {
    case windows, files, disk, system, network, everyday
    public var title: String {
        switch self {
        case .windows: return L("Windows")
        case .files: return L("Files")
        case .disk: return L("Disk")
        case .system: return L("System")
        case .network: return L("Network")
        case .everyday: return L("Everyday")
        }
    }
    public var symbol: String {
        switch self {
        case .windows: return "macwindow.on.rectangle"
        case .files: return "doc.on.doc"
        case .disk: return "internaldrive"
        case .system: return "cpu"
        case .network: return "network"
        case .everyday: return "sun.max"
        }
    }
}

/// A macOS permission some tools need.
public enum Permission: String, CaseIterable, Codable, Sendable {
    case accessibility, inputMonitoring, screenRecording, fullDiskAccess, localNetwork, notifications
    public var title: String {
        switch self {
        case .accessibility: return L("Accessibility")
        case .inputMonitoring: return L("Input Monitoring")
        case .screenRecording: return L("Screen Recording")
        case .fullDiskAccess: return L("Full Disk Access")
        case .localNetwork: return L("Local Network")
        case .notifications: return L("Notifications")
        }
    }
    /// Why a tool asks, in one line.
    public var why: String {
        switch self {
        case .accessibility: return L("Lets window and pointer tools move and resize other apps' windows.")
        case .inputMonitoring: return L("Lets pointer and presenter tools notice keys and clicks in other apps.")
        case .screenRecording: return L("Lets pinned copies and presenter tools show what is on screen.")
        case .fullDiskAccess: return L("Lets search, disk and cleaning tools see every folder (names and sizes only).")
        case .localNetwork: return L("Lets the network scanner find devices on your network.")
        case .notifications: return L("Lets tools tell you when a scan, conversion or timer ends.")
        }
    }
    /// Why one tool asks (its own page): the general line names other tools' features (run 2: the Presenter page
    /// spoke of "pinned copies", a Window Zones feature).
    public func why(forTool id: String) -> String {
        switch (self, id) {
        case (.screenRecording, "presenter"): return L("Lets Presenter Tools take a picture of the screen for zoom, drawing on a still picture, the blur pen and the break background.")
        case (.screenRecording, "zones"): return L("Lets pinned copies show the window's contents.")
        case (.inputMonitoring, "presenter"): return L("Lets Presenter Tools show the keys you press and notice the drawing keys in other apps.")
        case (.inputMonitoring, "pointer"): return L("Lets Pointer Tools notice clicks and key presses in other apps.")
        case (.accessibility, "zones"): return L("Lets Window Zones move and resize other apps' windows.")
        case (.accessibility, "workspaces"): return L("Lets Workspaces read, move and resize other apps' windows.")
        default: return why
        }
    }

    /// macOS has no way to read this status; it asks on first use.
    public var statusIsReadable: Bool { self != .localNetwork }
}

/// A part of a tool with its own switch (as the pointer tools have).
public struct ToolPart: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var summary: String
    public var defaultOn: Bool
    public init(id: String, name: String, summary: String, defaultOn: Bool = true) {
        self.id = id; self.name = name; self.summary = summary; self.defaultOn = defaultOn
    }
}

/// A command-line and URL action a tool offers: `grabwell-toolbox run <tool> <action> [arguments]`.
public struct CLIAction: Hashable, Sendable {
    public var name: String
    public var arguments: String
    public var summary: String
    public init(_ name: String, arguments: String = "", summary: String) {
        self.name = name; self.arguments = arguments; self.summary = summary
    }
}

/// One tool: what Home, the sidebar, the menu bar, the command line and the permission checker know about it.
/// The tool's settings page, menu section and behaviour live in the app (`ToolModule`); this is the shared part.
public struct ToolDescriptor: Identifiable, Hashable, Sendable {
    public var id: String
    public var group: ToolGroup
    public var name: String
    public var symbol: String
    /// One line for Home and the menu.
    public var summary: String
    /// What it does and how to use it (intro page, help).
    public var intro: String
    public var tips: [String]
    public var permissions: [Permission]
    public var defaultEnabled: Bool
    /// Has a window of its own (it gets a Quick actions button).
    public var hasWindow: Bool
    /// The milestone that builds it; `isBuilt` turns true when it does.
    public var milestone: Int
    public var isBuilt: Bool
    public var parts: [ToolPart]
    public var cliActions: [CLIAction]
    /// Extra words for settings search.
    public var keywords: [String]
    /// Version that first shipped the tool (NEW badge until the user has seen it).
    public var since: String

    public init(id: String, group: ToolGroup, name: String, symbol: String, summary: String, intro: String,
                tips: [String] = [], permissions: [Permission] = [], defaultEnabled: Bool = true, hasWindow: Bool = false,
                milestone: Int, isBuilt: Bool = false, parts: [ToolPart] = [], cliActions: [CLIAction] = [],
                keywords: [String] = [], since: String = "") {
        self.id = id; self.group = group; self.name = name; self.symbol = symbol; self.summary = summary
        self.intro = intro; self.tips = tips; self.permissions = permissions; self.defaultEnabled = defaultEnabled
        self.hasWindow = hasWindow; self.milestone = milestone; self.isBuilt = isBuilt; self.parts = parts
        self.cliActions = cliActions; self.keywords = keywords; self.since = since
    }

    /// Settings key of this tool's own settings value.
    public var settingsKey: String { "settings.tool.\(id)" }
}

/// Every tool, in sidebar order. Later milestones fill in their entry (isBuilt, parts, CLI actions, permissions).
public enum ToolCatalog {
    /// A `var` only so the app's self-test can stand in a built tool; nothing else changes it at run time.
    public static var all: [ToolDescriptor] = [
        ToolDescriptor(
            id: "zones", group: .windows, name: L("Window Zones"), symbol: "rectangle.split.3x1",
            summary: L("Snap windows into zones you lay out yourself."),
            intro: L("Lay out zones for each display, then hold a key while dragging a window to drop it into a zone. Pin a copy of any window on top."),
            tips: [L("Hold ⇧ while dragging a window to see the zones; drop it into one. Near the line between two zones it fills both."),
                   L("⌃⌥⌘` opens the layout editor: pick a template or draw your own grid or canvas layout for each display."),
                   L("Give a layout a number key, then ⌃⌥⌘ and that number switches to it."),
                   L("⌃⌥⌘T pins a live copy of the front window on top. Click the copy to use the real window."),
                   L("Grab and move: hold ⌃⌘ and drag anywhere inside a window; right-drag resizes.")],
            permissions: [.accessibility, .screenRecording], hasWindow: true, milestone: 2, isBuilt: true,
            parts: [
                ToolPart(id: "drag", name: L("Drag to zones"), summary: L("Hold ⇧ while dragging a window to drop it into a zone.")),
                ToolPart(id: "keys", name: L("Zone shortcuts"), summary: L("⌃⌥⌘ shortcuts: layout editor, layouts 0–9, moving between zones.")),
                ToolPart(id: "edges", name: L("Snap at screen edges"), summary: L("Drag a window to an edge or corner for a half, quarter or your own action."), defaultOn: false),
                ToolPart(id: "palette", name: L("Palette on the green button"), summary: L("Hover over a window's green button for a palette of places."), defaultOn: false),
                ToolPart(id: "grab", name: L("Grab and move"), summary: L("Hold ⌃⌘ and drag anywhere in a window to move it; right-drag to resize."), defaultOn: false),
                ToolPart(id: "pin", name: L("Pin a copy on top"), summary: L("⌃⌥⌘T floats a live copy of the front window above the others.")),
            ],
            cliActions: ZonesCLI.actions,
            keywords: ["layout", "snap", "fancyzones", "grid", "always on top", "pin", "moom", "grab", "move", "resize", "tile"],
            since: "0.1.0"),
        ToolDescriptor(
            id: "workspaces", group: .windows, name: L("Workspaces"), symbol: "square.stack.3d.up",
            summary: L("Open a set of apps in their places, and put windows back when displays change."),
            intro: L("Save the apps you use together with where their windows go, and open them all at once. When a display is added or removed, windows go back where they were."),
            tips: [L("⌃⌥⌘W opens the Workspaces editor. Arrange your apps, then Create Workspace records them and where their windows are."),
                   L("Launch a workspace from its card, the menu bar menu, a launcher file on the Desktop or in the Dock, or the command line."),
                   L("Windows go back by themselves when you plug in or unplug a display and after sleep; each display setup keeps its own positions."),
                   L("Store Window Positions in the menu keeps a set by hand; profiles keep several sets for the same displays."),
                   L("Only windows on the current Space can be moved: macOS has no public way to reach other Spaces.")],
            permissions: [.accessibility], hasWindow: true, milestone: 3, isBuilt: true,
            parts: [
                ToolPart(id: "launch", name: L("Workspaces"), summary: L("Named sets of apps opened in their places in one step.")),
                ToolPart(id: "restore", name: L("Put windows back"), summary: L("After display changes, sleep and app launches; stored positions and profiles.")),
            ],
            cliActions: WorkspacesCLI.actions,
            keywords: ["display", "monitor", "restore", "arrange", "launch", "workspace", "layout", "profile", "stay", "sleep", "wake", "dock"],
            since: "0.1.0"),
        ToolDescriptor(
            id: "filetools", group: .files, name: L("File Tools"), symbol: "wand.and.stars",
            summary: L("Rename many files at once, resize and convert pictures, new files from templates."),
            intro: L("Right-click files in Finder to rename them in bulk with a live preview, resize or convert pictures, make a new file from a template, or check a file's checksum."),
            tips: [L("Right-click files in Finder › Grabwell Toolbox › Rename… to rename them with a live preview. The Finder extension may need switching on once: this page shows its state. System Settings lists it as “Finder menu” under File Provider."),
                   L("Without the Finder extension, the same commands are in Finder's Services menu (right-click › Services, or Quick Actions)."),
                   L("Drop files on the rename, resize or checksum window, or use Add Files…; Undo Last Rename in the menu bar menu puts a batch back, even after the window is closed."),
                   L("Right-click a folder's background › New File Here makes a file from your templates; you are asked for its name first."),
                   L("Resize and convert keeps originals unless you choose otherwise; replaced originals go to the Trash."),
                   L("From Terminal: run filetools resize *.heic --width 1600 --format jpeg, or run filetools checksum file.dmg.")],
            hasWindow: true, milestone: 5, isBuilt: true,
            parts: [
                ToolPart(id: "rename", name: L("Batch rename"), summary: L("Rename many files and folders at once with a live preview, rules, counters and dates.")),
                ToolPart(id: "images", name: L("Resize and convert pictures"), summary: L("Presets for sizes and formats (HEIC, WebP, AVIF where this Mac writes them), metadata, rotation.")),
                ToolPart(id: "templates", name: L("New file from templates"), summary: L("New File Here in Finder's right-click menu, from your templates folder.")),
                ToolPart(id: "checksums", name: L("Checksums"), summary: L("MD5, SHA-1, SHA-256 and more, checked against checksum files or a pasted hash.")),
                ToolPart(id: "automation", name: L("Drop zones and watched folders"), summary: L("Convert files dropped on coloured tiles, or arriving in a folder."), defaultOn: false),
            ],
            cliActions: FileToolsCLI.actions,
            keywords: ["rename", "image", "resize", "convert", "heic", "webp", "avif", "checksum", "hash", "sha256", "md5", "template", "finder", "new file", "powerrename", "regex", "counter"],
            since: "0.1.0"),
        ToolDescriptor(
            id: "previews", group: .files, name: L("Previews"), symbol: "eye",
            summary: L("Quick Look previews for code, Markdown, SVG, CSV, JSON, 3D files and more."),
            intro: L("Press Space on a file in Finder to see code with colours, rendered Markdown, SVG pictures, tables and 3D models."),
            tips: [L("Press Space on a file in Finder to preview it; the preview pane and column view show the same previews."),
                   L("Each family (Markdown, code, pictures, 3D) is its own extension under System Settings › General › Login Items & Extensions › Quick Look (Markdown previews, Code and data previews, Picture previews, 3D model and printing previews, Thumbnails); this page shows their state."),
                   L("On macOS 26 and later, Apple's own previews answer CSV, TSV, SVG, STL and OBJ files before any app's; the preview sample window still shows ours."),
                   L("macOS keeps some types for itself (.ts, .html, and on some versions .json and .xml): open them in the preview sample window instead."),
                   L("Settings reach the next preview you open; a preview already open keeps what it showed."),
                   L("From Terminal: run previews render notes.md --out notes.html, or run previews check file.ts.")],
            hasWindow: true, milestone: 6, isBuilt: true,
            cliActions: PreviewCLI.actions,
            keywords: ["quick look", "markdown", "svg", "csv", "json", "code", "thumbnail", "syntax", "highlight", "stl", "gcode", "qoi", "3d", "preview pane", "peek", "space"],
            since: "0.1.0"),
        ToolDescriptor(
            id: "search", group: .files, name: L("File Search"), symbol: "magnifyingglass",
            summary: L("Find any file by name the moment you type."),
            intro: L("Type part of a name and see matching files from all your disks at once. Filters, wildcards, regular expressions, sizes and dates."),
            tips: [L("Space means AND, | means OR, ! means NOT: `report | invoice !draft`."),
                   L("`ext:pdf size:>10mb dm:thisyear` finds large PDFs changed this year."),
                   L("End a folder path with / to search only inside it: `~/Documents/ budget`."),
                   L("Filters and bookmarks keep searches you use often, with their columns and sort.")],
            permissions: [.fullDiskAccess], defaultEnabled: false, hasWindow: true, milestone: 7, isBuilt: true,
            cliActions: SearchCLI.actions,
            keywords: ["find", "everything", "index", "name", "spotlight", "wildcard", "regex", "file list", "efu", "bookmark", "filter", "voidtools", "wiztree", "locate"],
            since: "0.1.0"),
        ToolDescriptor(
            id: "disk", group: .disk, name: L("Disk Space"), symbol: "chart.pie",
            summary: L("See what takes up space, find duplicates, clean junk and remove apps fully."),
            intro: L("Map a disk or folder to see what is big, find duplicate files and similar photos, clean caches and leftovers, and remove apps with the files they leave behind. Everything goes to the Trash first."),
            tips: [L("Scan a disk or folder, then click a tile or row to see where it is; double-click zooms in."),
                   L("Info explains space the scan can't see: purgeable space, local snapshots, other volumes and folders it couldn't read."),
                   L("Everything you remove goes to the Trash first, and Undo puts it back. Clones and hard links are counted honestly."),
                   L("Duplicates: a Reference folder is searched but never changed; its files are always the kept copy."),
                   L("From Terminal: run disk scan ~/Projects --csv sizes.csv --png map.png.")],
            permissions: [.fullDiskAccess], hasWindow: true, milestone: 8, isBuilt: true,
            parts: [
                ToolPart(id: "space", name: L("Space map"), summary: L("Treemap and sunburst of disks and folders, with reports, filters and export.")),
                ToolPart(id: "duplicates", name: L("Duplicates"), summary: L("Identical files, similar names, music and similar photos, with safe selection.")),
                ToolPart(id: "cleaner", name: L("Cleaner"), summary: L("Caches, logs and other junk reviewed before it goes to the Trash; large and old files.")),
                ToolPart(id: "uninstaller", name: L("Uninstaller"), summary: L("Removes an app with the files it leaves behind.")),
                ToolPart(id: "trashwatch", name: L("Trash watcher"), summary: L("Offers an app's leftovers when you drag the app to the Trash in Finder."), defaultOn: false),
            ],
            cliActions: DiskCLI.actions,
            keywords: ["space", "treemap", "sunburst", "duplicates", "similar photos", "cleaner", "junk", "cache", "uninstall", "leftovers", "storage", "wiztree", "daisydisk", "purgeable", "snapshot"],
            since: "0.1.0"),
        ToolDescriptor(
            id: "system", group: .system, name: L("System Diagnostics"), symbol: "waveform.path.ecg",
            summary: L("Processes, launch items, drive health, sensors and hardware at a glance."),
            intro: L("See every process and what it uses, which app holds a file open, what starts with your Mac, how healthy your drives are, temperatures and hardware details, with a monitor in the menu bar."),
            tips: [L("Right-click a file or folder in Finder and choose What's Using This? to see which apps hold it open."),
                   L("Processes: type in the filter box to narrow the list; double-click a process for its details."),
                   L("Launch items: Save keeps today's list; Compare shows what was added, removed or changed since."),
                   L("From Terminal: run system locks ~/Documents/report.pdf --wait --timeout 5000.")],
            permissions: [.fullDiskAccess], hasWindow: true, milestone: 9, isBuilt: true,
            parts: [
                ToolPart(id: "processes", name: L("Processes"), summary: L("Every process with CPU, memory, energy, disk and network, as a list or tree.")),
                ToolPart(id: "locks", name: L("What's using this"), summary: L("Which processes hold a file or folder open, also when a disk won't eject.")),
                ToolPart(id: "connections", name: L("Connections"), summary: L("Every TCP and UDP endpoint with the process that owns it.")),
                ToolPart(id: "launchitems", name: L("Launch items"), summary: L("What starts with your Mac, with a task editor for your own agents.")),
                ToolPart(id: "drives", name: L("Drive health"), summary: L("Each drive's health verdict, details, temperature and alarms.")),
                ToolPart(id: "hardware", name: L("System information"), summary: L("CPU, memory, disk, network, GPU, battery, sensors and the hardware tree.")),
                ToolPart(id: "usb", name: L("USB devices"), summary: L("Devices connected now and seen before, with plug-in actions.")),
                ToolPart(id: "monitor", name: L("Menu bar monitor"), summary: L("Readings in the menu bar with a popup and alerts."), defaultOn: false),
            ],
            cliActions: DiagCLI.actions,
            keywords: ["process", "activity", "launch agent", "login items", "smart", "sensor", "usb", "cpu", "memory", "file lock", "locksmith", "lsof", "tcpview", "autoruns", "knockknock", "temperature", "battery", "fan", "drive health", "crystaldiskinfo", "stats", "istat"],
            since: "0.1.0"),
        ToolDescriptor(
            id: "network", group: .network, name: L("Network Tools"), symbol: "point.3.connected.trianglepath.dotted",
            summary: L("Hosts file editor, network scanner, traffic per app and a DNS switcher."),
            intro: L("Edit the hosts file safely with profiles and undo, find devices on your network, see which apps use the network, and switch DNS servers after a speed test."),
            tips: [L("Hosts Editor: switch a line off instead of deleting it; Save writes the file once and asks for your password."),
                   L("Profiles: keep several hosts files and switch between them from the menu bar; downloaded lists update by themselves and wait for you to apply them."),
                   L("Network Scanner: the range starts as your own network; press Start. The view filter only hides rows, it never deletes them."),
                   L("DNS Switcher: run Fastest DNS to time every server, then apply the quickest with one password prompt."),
                   L("From Terminal: run network scan 192.168.1.1-254 -o devices.csv, or run network dns apply Cloudflare.")],
            permissions: [.localNetwork], hasWindow: true, milestone: 10, isBuilt: true,
            parts: [
                ToolPart(id: "hosts", name: L("Hosts editor"), summary: L("Edit the hosts file as a table or text, with profiles, undo and backups.")),
                ToolPart(id: "scanner", name: L("Network scanner"), summary: L("Find the devices on your network, their names, makers and open ports.")),
                ToolPart(id: "traffic", name: L("Traffic per app"), summary: L("Which apps use the network, with graphs, usage totals and alerts.")),
                ToolPart(id: "dns", name: L("DNS switcher"), summary: L("Switch DNS servers after timing them, IPv4 and IPv6.")),
            ],
            cliActions: NetworkCLI.actions,
            keywords: ["hosts", "dns", "lan", "ip", "scanner", "traffic", "bandwidth", "gas mask", "angry ip", "glasswire", "dns jumper", "wake on lan", "port scan", "nettop"],
            since: "0.1.0"),
        ToolDescriptor(
            id: "awake", group: .everyday, name: L("Keep Awake"), symbol: "cup.and.saucer",
            summary: L("Keep your Mac awake for a while, until a time, or while something runs."),
            intro: L("Stop your Mac from sleeping indefinitely, for a set time, until a time, while an app or a download runs, or by rules such as an external display being connected, with or without keeping the display on."),
            tips: [L("Click the cup in the menu bar to keep awake with your default duration; click again to allow sleep. Right-click it for the menu."),
                   L("“Keep screen on” stops the display from sleeping too; otherwise only the Mac stays awake."),
                   L("Rules start keeping awake by themselves, for example while an external display is connected or an app runs."),
                   L("From Terminal: run awake start 1h30m, run awake start --until 18:30, run awake start --parent (until that Terminal window's shell ends)."),
                   L("Keep Awake only asks macOS to stay awake while it runs; it doesn't change your power settings (except closed-lid mode, which asks first).")],
            milestone: 4, isBuilt: true, cliActions: AwakeCLI.actions,
            keywords: ["sleep", "caffeine", "caffeinate", "amphetamine", "display", "power", "battery", "lid", "screen saver", "awake"],
            since: "0.1.0"),
        ToolDescriptor(
            id: "pointer", group: .everyday, name: L("Pointer Tools"), symbol: "cursorarrow.rays",
            summary: L("Find the pointer, highlight clicks, crosshairs and jumping across screens."),
            intro: L("Press ⌃ twice or shake the mouse to find the pointer, highlight clicks and the pointer, draw crosshairs through it, jump it between displays and let it wrap around the screen edges."),
            tips: [L("Press the left ⌃ key twice to dim the screen around the pointer; move, click or press a key and it goes away."),
                   L("⌃⌥⇧H shows your clicks as circles or ripples, ⌃⌥⇧C puts a halo around the pointer, ⌃⌥⇧S darkens everything but the pointer."),
                   L("⌃⌥⇧P draws crosshairs through the pointer."),
                   L("⌃⌥⇧J shows all your displays small: click a spot, or press a display's number, to move the pointer there."),
                   L("Pointer Wrap: push the pointer off one edge and it comes back at the opposite edge.")],
            permissions: [.inputMonitoring, .accessibility], defaultEnabled: false, milestone: 4, isBuilt: true,
            parts: [
                ToolPart(id: "find", name: L("Find My Pointer"), summary: L("Press ⌃ twice or shake the mouse to spotlight the pointer.")),
                ToolPart(id: "highlighter", name: L("Click highlighter and halo"), summary: L("Circles or ripples where you click, a halo or a spotlight around the pointer.")),
                ToolPart(id: "crosshairs", name: L("Crosshairs"), summary: L("Lines through the pointer across the whole screen.")),
                ToolPart(id: "jump", name: L("Pointer Jump"), summary: L("A map of your displays: click to move the pointer there."), defaultOn: false),
                ToolPart(id: "wrap", name: L("Pointer Wrap"), summary: L("Leaving one screen edge brings the pointer back at the opposite edge."), defaultOn: false),
                ToolPart(id: "gliding", name: L("Gliding cursor"), summary: L("Click anywhere with one key: sweeping lines you stop with presses."), defaultOn: false),
            ],
            cliActions: PointerCLI.actions,
            keywords: ["mouse", "cursor", "highlight", "crosshair", "find my mouse", "shake", "spotlight", "halo", "ripple", "jump", "wrap", "click"],
            since: "0.1.0"),
        ToolDescriptor(
            id: "presenter", group: .everyday, name: L("Presenter Tools"), symbol: "person.wave.2",
            summary: L("Show the keys you press, draw on the screen, zoom in and a break timer."),
            intro: L("Show the keys you press in bubbles, draw on the screen while a key is held, zoom into a still picture of the screen, and count down a break. The pointer spotlight and halo are in Pointer Tools."),
            tips: [L("⌃⌥⌘K shows the keys you press in bubbles at the bottom left; drag a bubble to move them. Keys typed into password fields are never shown."),
                   L("Hold ⌃⌥⇧D and draw; let go and the drawings fade after a few seconds. A short tap keeps drawing on until ⎋."),
                   L("While drawing, press / for every key: R G B O Y P W K colours, ⇧ for a highlighter, ⌘Z undo, E erase all (undo brings it back)."),
                   L("⌃⌥⇧Z zooms into a still picture of the screen: move the pointer to look around, scroll or ↑ ↓ to zoom, click to draw, ⎋ to leave."),
                   L("⌃⌥⇧B starts the break timer: ↑ ↓ add or remove a minute, ← → ten seconds, ⎋ ends it.")],
            permissions: [.inputMonitoring, .screenRecording], defaultEnabled: false, milestone: 11, isBuilt: true,
            parts: [
                ToolPart(id: "keys", name: L("Keystroke display"), summary: L("The keys you press in bubbles on screen, with clicks if you like.")),
                ToolPart(id: "draw", name: L("Draw on screen"), summary: L("Hold a key and draw: pen, highlighter, shapes, arrows, text.")),
                ToolPart(id: "zoom", name: L("Zoom"), summary: L("Zoom into a still picture of the screen and draw on it.")),
                ToolPart(id: "breaktimer", name: L("Break timer"), summary: L("A full-screen countdown you can change while it runs.")),
            ],
            cliActions: PresenterCLI.actions,
            keywords: ["keystroke", "keycastr", "keys", "spotlight", "draw", "annotate", "zoom", "zoomit", "presentify", "break", "timer", "countdown", "highlighter", "whiteboard", "presentation"],
            since: "0.1.0"),
    ]

    public static func tool(_ id: String) -> ToolDescriptor? { all.first { $0.id == id } }

    /// Marks a tool built or not (self-test only).
    public static func setBuilt(_ id: String, _ built: Bool) {
        if let i = all.firstIndex(where: { $0.id == id }) { all[i].isBuilt = built }
    }

    public static func tools(in group: ToolGroup) -> [ToolDescriptor] { all.filter { $0.group == group } }

    /// Accepts a tool id or its name in any case ("keep awake", "Keep-Awake", "awake").
    public static func find(_ text: String) -> ToolDescriptor? {
        let norm = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let t = norm(text)
        return all.first { norm($0.id) == t } ?? all.first { norm($0.name) == t }
    }
}

/// What an organisation's configuration profile forces (read from managed preferences by the app).
public struct ManagedPolicy: Equatable, Sendable {
    /// Tool id → forced on or off.
    public var forcedTools: [String: Bool] = [:]
    /// Update checks forced on or off.
    public var forcedUpdateChecks: Bool?
    public init(forcedTools: [String: Bool] = [:], forcedUpdateChecks: Bool? = nil) {
        self.forcedTools = forcedTools; self.forcedUpdateChecks = forcedUpdateChecks
    }
    public func isLocked(_ tool: String) -> Bool { forcedTools[tool] != nil }
    /// Managed-preference key for a tool (e.g. "ManagedTool.zones" = true/false in a profile).
    public static func key(forTool id: String) -> String { "ManagedTool.\(id)" }
    public static let updateChecksKey = "ManagedUpdateChecks"
}

/// Which tools are on.
public enum ToolStates {
    /// The switch position: the user's choice, the default, or what the organisation forces.
    public static func isEnabled(_ tool: ToolDescriptor, in s: AppSettings, managed: ManagedPolicy = .init()) -> Bool {
        if let forced = managed.forcedTools[tool.id] { return forced }
        return s.enabled[tool.id] ?? tool.defaultEnabled
    }

    /// Running now: switched on, built, and not paused.
    public static func isActive(_ tool: ToolDescriptor, in s: AppSettings, managed: ManagedPolicy = .init()) -> Bool {
        tool.isBuilt && !s.paused && isEnabled(tool, in: s, managed: managed)
    }

    public static func isPartEnabled(_ part: ToolPart, of tool: ToolDescriptor, in s: AppSettings) -> Bool {
        s.enabled["\(tool.id)/\(part.id)"] ?? part.defaultOn
    }

    public enum ChangeError: Error, Equatable, LocalizedError {
        case unknownTool(String), managed(String), notBuilt(String)
        public var errorDescription: String? {
            switch self {
            case .unknownTool(let t): return Lf(L("There is no tool called “%@”. `list` shows them all."), t)
            case .managed(let n): return Lf(L("%@ is managed by your organisation and can't be changed."), n)
            case .notBuilt(let n): return Lf(L("%@ arrives in a later version."), n)
            }
        }
    }

    /// Turns a tool on or off, refusing managed and not-yet-built tools.
    public static func set(_ text: String, on: Bool, in s: inout AppSettings, managed: ManagedPolicy = .init()) throws -> ToolDescriptor {
        guard let tool = ToolCatalog.find(text) else { throw ChangeError.unknownTool(text) }
        if managed.isLocked(tool.id) { throw ChangeError.managed(tool.name) }
        if !tool.isBuilt && on { throw ChangeError.notBuilt(tool.name) }
        s.enabled[tool.id] = on
        return tool
    }

    /// Home's tool order.
    public static func sorted(_ tools: [ToolDescriptor], by sort: ToolSort, in s: AppSettings, managed: ManagedPolicy = .init()) -> [ToolDescriptor] {
        switch sort {
        case .alphabetical:
            return tools.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .byStatus:
            func rank(_ t: ToolDescriptor) -> Int { isActive(t, in: s, managed: managed) ? 0 : t.isBuilt ? 1 : 2 }
            return tools.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    /// The popover's items: the user's order first, then the rest in catalogue order, minus hidden ones.
    public static func quickAccessItems(_ s: AppSettings, managed: ManagedPolicy = .init()) -> [ToolDescriptor] {
        let candidates = ToolCatalog.all.filter { isActive($0, in: s, managed: managed) }
        var out: [ToolDescriptor] = s.quickAccessOrder.compactMap { id in candidates.first { $0.id == id } }
        out += candidates.filter { c in !out.contains { $0.id == c.id } }
        return out.filter { !s.quickAccessHidden.contains($0.id) }
    }
}

/// First-run presets: which tools to switch on.
public enum SetupPreset: String, CaseIterable, Sendable {
    case basic, recommended, everything
    public var title: String { self == .basic ? L("Basic") : self == .recommended ? L("Recommended") : L("Everything") }
    public var summary: String {
        switch self {
        case .basic: return L("Keep awake, file search and file tools. File search sees every folder with Full Disk Access.")
        case .recommended: return L("Adds window zones, previews, disk space and system diagnostics.")
        case .everything: return L("Every tool.")
        }
    }
    public var tools: Set<String> {
        switch self {
        case .basic: return ["awake", "search", "filetools"]
        case .recommended: return ["awake", "search", "filetools", "zones", "previews", "disk", "system"]
        case .everything: return Set(ToolCatalog.all.map(\.id))
        }
    }
    /// Applies the preset to the switches (tools not in it are switched off).
    public func apply(to s: inout AppSettings, managed: ManagedPolicy = .init()) {
        for t in ToolCatalog.all where !managed.isLocked(t.id) { s.enabled[t.id] = tools.contains(t.id) }
    }
    /// Permissions the chosen tools need, in a stable order.
    public func permissions() -> [Permission] {
        let needed = Set(ToolCatalog.all.filter { tools.contains($0.id) }.flatMap(\.permissions))
        return Permission.allCases.filter { needed.contains($0) }
    }
}
