import Foundation

/// System Diagnostics settings (one JSON value; defaults for missing keys come from the store).
public struct DiagSettings: Codable, Equatable, Sendable {
    public var processes = ProcessSettings()
    public var locks = LockSettings()
    public var connections = ConnectionSettings()
    public var launch = LaunchSettings()
    public var drives = DriveSettings()
    public var sensors = SensorSettings()
    public var usb = USBSettings()
    public var monitor = MonitorSettings()
    public var extras = DiagExtraSettings()
    public var alerts = AlertRule.defaults
    public var fahrenheit = false
    public var hideSerials = true
    /// What System Information shows when opened without a choice: the last tab, the summary, sensors or hardware.
    public var infoStart: InfoStart = .last
    /// How read and write (or in and out) speeds share a graph.
    public var pairGraph: PairGraph = .combined
    public enum PairGraph: String, Codable, CaseIterable, Sendable { case combined, separate, stacked, opposed
        public var title: String { switch self { case .combined: return L("Two lines"); case .separate: return L("Separate graphs"); case .stacked: return L("Stacked"); case .opposed: return L("Opposed (written below)") } }
    }
    public enum InfoStart: String, Codable, CaseIterable, Sendable { case last, summary, sensors, hardware
        public var title: String { switch self { case .last: return L("The last tab"); case .summary: return L("The summary"); case .sensors: return L("Sensors only"); case .hardware: return L("The hardware tree") } }
    }
    public init() {}
}

public struct ProcessSettings: Codable, Equatable, Sendable {
    /// Seconds between refreshes; 0 = paused.
    public var interval: Double = 2
    public static let intervals: [Double] = [0.5, 1, 2, 5, 10]
    public var tab: ProcTab = .cpu
    public var tree = false
    public var filter: ProcFilter = .all
    public var columns: [String: [ProcColumn]] = [:]
    public var widths: [String: Double] = [:]
    /// Sort column and direction per tab.
    public var sort: [String: ProcColumn] = [:]
    public var ascending: [String: Bool] = [:]
    public var columnSets: [ProcColumnSet] = []
    public var heatmap = true
    public var colours = true
    public var colourOff: Set<ProcKind> = []
    public var colourLight: [String: String] = [:]
    public var colourDark: [String: String] = [:]
    public var highlightSeconds: Double = 2
    public var scrollToNew = false
    /// Highlight processes that just started or ended (for `highlightSeconds`).
    public var highlightNew = true
    /// App and program icons beside each name.
    public var icons = true
    /// Small CPU, memory and disk graphs in the toolbar.
    public var toolbarGraphs = true
    /// Guide lines for each level in the tree view.
    public var treeLines = false
    public var fractionalCPU = true
    public var lowerPane: LowerPane = .none
    public var confirmQuit = true
    public var verifySignatures = false
    public var statusItems: [StatusItem] = [.cpu, .memory, .count]
    public var groupHelpers = false
    public enum LowerPane: String, Codable, CaseIterable, Sendable { case none, libraries, files, threads
        public var title: String { switch self { case .none: return L("Hidden"); case .libraries: return L("Libraries"); case .files: return L("Open files"); case .threads: return L("Threads") } }
    }
    public enum StatusItem: String, Codable, CaseIterable, Sendable { case cpu, memory, count, threads, refreshed
        public var title: String { switch self { case .cpu: return L("CPU use"); case .memory: return L("Memory used"); case .count: return L("Process count"); case .threads: return L("Thread count"); case .refreshed: return L("Last refresh") } }
    }
    public init() {}
    public func columns(for tab: ProcTab) -> [ProcColumn] { columns[tab.rawValue] ?? tab.defaultColumns }
    public func colour(_ k: ProcKind, dark: Bool) -> String? {
        guard colours, !colourOff.contains(k) else { return nil }
        return dark ? (colourDark[k.rawValue] ?? k.defaults.dark) : (colourLight[k.rawValue] ?? k.defaults.light)
    }
}

public struct LockSettings: Codable, Equatable, Sendable {
    /// Off by default: ending even your own processes asks first.
    public var skipConfirmOwn = false
    public init() {}
}

public struct ConnectionSettings: Codable, Equatable, Sendable {
    public var resolveNames = true
    public var filter = EndpointFilter()
    public var interval: Double = 1
    public init() {}
}

public struct LaunchSettings: Codable, Equatable, Sendable {
    public var view = LaunchView()
    public var verifySignatures = true
    public var hashes = true
    public var onlyThisUser = false
    /// VirusTotal lookups need the user's own key (kept in the Keychain) and this switch.
    public var virusTotal = false
    public var scanAtLogin = false
    public var askElevated = true
    public var rememberElevated = false
    public var changeWatcher = false
    public var changeWatcherAsked = false
    public var smartFolders: [TaskSmartFolder] = []
    public var editorFontSize: Double = 12
    public var keepRevisions = true
    /// List, icon grid or a timeline of the next scheduled runs.
    public var layout: LaunchLayout = .list
    /// The user's tags per item (item id = its file path).
    public var tags: [String: [String]] = [:]
    /// Items the change watcher leaves alone (plist paths).
    public var unwatched: Set<String> = []
    /// Script editor: wrap long lines.
    public var scriptWrap = false
    public init() {}
}

public struct DriveSettings: Codable, Equatable, Sendable {
    /// Minutes between background checks (0 = off).
    public var autoRefresh = 0
    public static let refreshChoices = [0, 1, 3, 5, 10, 30, 60, 120, 180, 360, 720, 1440]
    /// Seconds to wait after a drive is attached or removed before rescanning (0 = don't).
    public var detectDelay = 10
    public static let delayChoices = [0, 5, 10, 20, 30]
    public var thresholds: [String: DriveThresholds] = [:]
    public var alarmSound = true
    public var notify = true
    public var hideNoSMART = false
    public var hideDetails = false
    public var sort: DriveSort = .device
    public var menuIcons: MenuIcons = .none
    /// Drive buttons shown at once; arrows page through the rest.
    public var shownCount = 8
    public static let countChoices = [8, 10, 16, 20]
    /// Copy and save the report with the raw identify and health-log bytes.
    public var rawDumps = false
    /// Alarm sound: volume 0–100 and an optional sound file (empty = the system alert).
    public var alarmVolume = 80
    public var alarmSoundFile = ""
    /// On an alarm, open a new mail message with the alarm text (nothing is sent without the user).
    public var mailOnAlarm = false
    public var mailTo = ""
    /// History graph: which value, every drive or only the selected one, and how many points.
    public var graphKey = "temperature"
    public var graphAllDrives = false
    public var graphPoints = 500
    public static let pointChoices = [100, 250, 500, 1000, 2000]
    public enum MenuIcons: String, Codable, CaseIterable, Sendable { case none, first, all
        public var title: String { switch self { case .none: return L("None"); case .first: return L("The startup drive"); case .all: return L("Every drive") } }
    }
    public init() {}
    public func thresholds(for d: DriveInfo) -> DriveThresholds { thresholds[d.id] ?? DriveThresholds.defaults(for: d) }
}

public struct SensorSettings: Codable, Equatable, Sendable {
    public var interval: Double = 2
    public static let intervals: [Double] = [1, 2, 3, 5, 10, 30]
    public var layout = SensorLayout()
    public var logOn = false
    public var logInterval = 60
    public var logFile = ""
    public var overlay: [String] = []
    public var exportReadings = false
    /// Own polling period per sensor id (seconds; missing = the common interval).
    public var periods: [String: Double] = [:]
    public init() {}
}

public struct USBSettings: Codable, Equatable, Sendable {
    public var columns = USBColumn.defaults
    public var sort = USBSort()
    public var filter = USBFilter()
    public var notifyConnect = false
    public var notifyDisconnect = false
    public var openOnConnect = false
    public var onConnect = ""
    public var onDisconnect = ""
    public var gmt = false
    public var milliseconds = false
    public var markConnected = true
    public var decodeSerials = false
    public var stripes = true
    public var gridLines = false
    public var idsFile = ""
    public var menuCount = false
    public init() {}
}

public struct MonitorSettings: Codable, Equatable, Sendable {
    public enum Module: String, Codable, CaseIterable, Sendable { case cpu, memory, disk, network, battery, sensors, gpu
        public var title: String {
            switch self { case .cpu: return L("CPU"); case .memory: return L("Memory"); case .disk: return L("Disk"); case .network: return L("Network"); case .battery: return L("Battery"); case .sensors: return L("Sensors"); case .gpu: return L("GPU") }
        }
        public var symbol: String {
            switch self { case .cpu: return "cpu"; case .memory: return "memorychip"; case .disk: return "internaldrive"; case .network: return "arrow.up.arrow.down"; case .battery: return "battery.75"; case .sensors: return "thermometer.medium"; case .gpu: return "cube" }
        }
        public var defaultTemplate: String {
            switch self {
            case .cpu: return "$cpu.total"; case .memory: return MenuTemplate.memoryDefault; case .disk: return "$disk.free"; case .network: return "↓$net.in ↑$net.out"
            case .battery: return "$battery.level"; case .sensors: return "$temp.max"; case .gpu: return "$gpu.total"
            }
        }
    }
    public enum Style: String, Codable, CaseIterable, Sendable { case text, graph, bar, pie, stack, icon
        public var title: String { switch self { case .text: return L("Text"); case .graph: return L("Line graph"); case .bar: return L("Bar"); case .pie: return L("Pie"); case .stack: return L("Stacked bar"); case .icon: return L("Icon only") } }
    }
    public struct ModuleSettings: Codable, Equatable, Sendable {
        public var on = false
        public var style: Style = .text
        public var template = ""
        public var interval: Double = 2
        public var topCount = 5
        public init() {}
    }
    public var paused = false
    public var combined = false
    public var modules: [String: ModuleSettings] = [:]
    public var dockGraph: DockGraph = .off
    public var exportFile = false
    public enum DockGraph: String, Codable, CaseIterable, Sendable { case off, cpu, memory, network, disk
        public var title: String { switch self { case .off: return L("App icon"); case .cpu: return L("CPU graph"); case .memory: return L("Memory graph"); case .network: return L("Network graph"); case .disk: return L("Disk graph") } }
    }
    public static let intervals: [Double] = [1, 2, 3, 5, 10, 15, 30, 60]
    public static let topCounts = [0, 3, 5, 8, 10, 15]
    public init() {}
    public func module(_ m: Module) -> ModuleSettings {
        var s = modules[m.rawValue] ?? ModuleSettings()
        if s.template.isEmpty { s.template = m.defaultTemplate }
        return s
    }
    public var activeModules: [Module] { paused ? [] : Module.allCases.filter { module($0).on } }
}

/// Bookkeeping kept between runs (not backed up): device history, drive readings, alarm times.
public struct DiagState: Codable, Equatable, Sendable {
    public var usbDevices: [USBDevice] = []
    public var usbFirstRun = true
    public var driveReadings: [String: DriveReading] = [:]
    public var driveHistory: [String: DriveHistory] = [:]
    public var temperatureAlarms: [String: Date] = [:]
    public var alarmLog: [String] = []
    public var elevatedChoice: Bool?
    public init() {}
    public mutating func logAlarm(_ s: String, at d: Date) {
        alarmLog.append("\(DiagFormat.dateTime(d))  \(s)")
        if alarmLog.count > 300 { alarmLog.removeFirst(alarmLog.count - 300) }
    }
    public static func decode(_ d: Data?) -> DiagState {
        guard let d else { return DiagState() }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(DiagState.self, from: d)) ?? DiagState()
    }
    public func encoded() -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; e.dateEncodingStrategy = .iso8601
        return (try? e.encode(self)) ?? Data()
    }
}

public enum DiagCLI {
    public static let actions: [CLIAction] = [
        CLIAction("locks", arguments: "<path…> [--kill] [--json] [--wait [--timeout ms]]", summary: L("List (or end) the processes using files or folders.")),
        CLIAction("processes", arguments: "[--csv] [--sort column] [--mine]", summary: L("List running processes.")),
        CLIAction("connections", arguments: "[--established] [--csv] [-n] [--process name|pid]", summary: L("List TCP and UDP endpoints.")),
        CLIAction("launchitems", arguments: "[--categories letters] [--csv|--tab|--json|--xml] [--hashes] [--all] [--verify] [--unsigned] [--utc]", summary: L("List launch items (what starts with the Mac).")),
        CLIAction("drives", arguments: "[--save file]", summary: L("Print or save the drive health report.")),
        CLIAction("usb", arguments: "[--csv|--tab|--xml|--html|--text] [--connected] [--is-connected name|serial|vid:pid] [--eject serial] [--sort column]", summary: L("List USB devices; check one is connected; eject by serial.")),
        CLIAction("hardware", arguments: "[--csv|--html|--xml]", summary: L("Print the hardware summary and sensors.")),
        CLIAction("open", arguments: "processes|locks|connections|launchitems|drives|sensors|usb|info [paths…]", summary: L("Open a System Diagnostics window.")),
    ]

    public struct ProcessRequest: Equatable, Sendable {
        public var csv = false
        public var mine = false
        public var sort: ProcColumn = .cpu
    }
    public static func parseProcesses(_ args: [String]) throws -> ProcessRequest {
        var r = ProcessRequest()
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--csv": r.csv = true
            case "--mine": r.mine = true
            case "--sort":
                i += 1
                guard i < args.count, let c = ProcColumn(rawValue: args[i]) else { throw LocksCLI.Failure(message: Lf(L("--sort needs a column: %@"), ProcColumn.allCases.filter(\.isNumeric).map(\.rawValue).joined(separator: ", ")), toErrorStream: false) }
                r.sort = c
            default: throw LocksCLI.Failure(message: Lf(L("Unknown option: %@"), args[i]), toErrorStream: true)
            }
            i += 1
        }
        return r
    }
}
