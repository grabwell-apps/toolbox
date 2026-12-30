import Foundation

/// Network Tools' settings (one JSON value, defaults for missing keys).
public struct NetworkSettings: Codable, Equatable, Sendable {
    public var hosts = HostsSettings()
    public var scanner = ScannerSettings()
    public var traffic = TrafficSettings()
    public var dns = DNSSettings()
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        hosts = (try? c.decode(HostsSettings.self, forKey: .hosts)) ?? HostsSettings()
        scanner = (try? c.decode(ScannerSettings.self, forKey: .scanner)) ?? ScannerSettings()
        traffic = (try? c.decode(TrafficSettings.self, forKey: .traffic)) ?? TrafficSettings()
        dns = (try? c.decode(DNSSettings.self, forKey: .dns)) ?? DNSSettings()
    }
}

public struct HostsSettings: Codable, Equatable, Sendable {
    public var showWarning = true
    public var backups = true
    /// Empty = the app's own folder.
    public var backupFolder = ""
    public var cleanup: HostsBackups.Cleanup = .ageAndCount
    public var keepCount = 5
    public var keepDays = 15
    public var encoding: HostsEncoding = .utf8
    public var indentActive = false
    public var additionalAtTop = true
    public var loopbackDuplicates = false
    public var syntaxColours = true
    public var remoteInterval = RemoteHosts.defaultInterval
    /// When another app changes the system hosts file and a profile is active: offer to put it back.
    public var offerRestore = false
    public var notifyActivated = true
    public var startInTable = true
    public init() {}
    enum CodingKeys: String, CodingKey { case showWarning, backups, backupFolder, cleanup, keepCount, keepDays, encoding, indentActive, additionalAtTop, loopbackDuplicates, syntaxColours, remoteInterval, offerRestore, notifyActivated, startInTable }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let x = HostsSettings()
        showWarning = (try? c.decode(Bool.self, forKey: .showWarning)) ?? x.showWarning
        backups = (try? c.decode(Bool.self, forKey: .backups)) ?? x.backups
        backupFolder = (try? c.decode(String.self, forKey: .backupFolder)) ?? x.backupFolder
        cleanup = (try? c.decode(HostsBackups.Cleanup.self, forKey: .cleanup)) ?? x.cleanup
        keepCount = (try? c.decode(Int.self, forKey: .keepCount)) ?? x.keepCount
        keepDays = (try? c.decode(Int.self, forKey: .keepDays)) ?? x.keepDays
        encoding = (try? c.decode(HostsEncoding.self, forKey: .encoding)) ?? x.encoding
        indentActive = (try? c.decode(Bool.self, forKey: .indentActive)) ?? x.indentActive
        additionalAtTop = (try? c.decode(Bool.self, forKey: .additionalAtTop)) ?? x.additionalAtTop
        loopbackDuplicates = (try? c.decode(Bool.self, forKey: .loopbackDuplicates)) ?? x.loopbackDuplicates
        syntaxColours = (try? c.decode(Bool.self, forKey: .syntaxColours)) ?? x.syntaxColours
        remoteInterval = RemoteHosts.clamp((try? c.decode(Double.self, forKey: .remoteInterval)) ?? x.remoteInterval)
        offerRestore = (try? c.decode(Bool.self, forKey: .offerRestore)) ?? x.offerRestore
        notifyActivated = (try? c.decode(Bool.self, forKey: .notifyActivated)) ?? x.notifyActivated
        startInTable = (try? c.decode(Bool.self, forKey: .startInTable)) ?? x.startInTable
    }
}

public struct ScannerSettings: Codable, Equatable, Sendable {
    public var options = ScanOptions()
    public var display: DisplayFilter = .alive
    public var labels = ScanLabels()
    public var confirmNewScan = true
    public var showSummary = true
    public var csvSeparator = ","
    public var macSeparator = ":"
    public var columns: [ScanColumn] = ScanColumn.defaults
    public var widths: [String: Double] = [:]
    public var openers: [Opener] = Openers.defaults
    public var favourites: [ScanFavourite] = []
    public var detailsPane = true
    /// A copy of the IEEE maker list the user chose (empty = the short built-in list).
    public var vendorFile = ""
    public init() {}
    enum CodingKeys: String, CodingKey { case options, display, labels, confirmNewScan, showSummary, csvSeparator, macSeparator, columns, widths, openers, favourites, detailsPane, vendorFile }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let x = ScannerSettings()
        options = (try? c.decode(ScanOptions.self, forKey: .options)) ?? x.options
        display = (try? c.decode(DisplayFilter.self, forKey: .display)) ?? x.display
        labels = (try? c.decode(ScanLabels.self, forKey: .labels)) ?? x.labels
        confirmNewScan = (try? c.decode(Bool.self, forKey: .confirmNewScan)) ?? x.confirmNewScan
        showSummary = (try? c.decode(Bool.self, forKey: .showSummary)) ?? x.showSummary
        csvSeparator = (try? c.decode(String.self, forKey: .csvSeparator)) ?? x.csvSeparator
        macSeparator = (try? c.decode(String.self, forKey: .macSeparator)) ?? x.macSeparator
        columns = (try? c.decode([ScanColumn].self, forKey: .columns)) ?? x.columns
        widths = (try? c.decode([String: Double].self, forKey: .widths)) ?? x.widths
        openers = (try? c.decode([Opener].self, forKey: .openers)) ?? x.openers
        favourites = (try? c.decode([ScanFavourite].self, forKey: .favourites)) ?? x.favourites
        detailsPane = (try? c.decode(Bool.self, forKey: .detailsPane)) ?? x.detailsPane
        vendorFile = (try? c.decode(String.self, forKey: .vendorFile)) ?? x.vendorFile
    }
}

public struct TrafficSettings: Codable, Equatable, Sendable {
    /// Keep counting while no traffic window is open (off: the Mac is shared and readings cost a little each second).
    public var recordInBackground = false
    public var reverseDNS = true
    public var units: TrafficFormat.Units = .bytes
    public var markIdle = true
    public var monitors: [String: Bool] = Dictionary(uniqueKeysWithValues: TrafficAlertKind.allCases.map { ($0.rawValue, $0.defaultOn) })
    public var notifications = true
    public var dataPlan = DataPlan()
    public var incognito = false
    public var incognitoApps: [String] = []
    /// VirusTotal check of the apps that use the network (off by default; uses the key saved in System Diagnostics).
    public var virusTotal = false
    public var virusTotalAuto = false
    public var removeUninstalled = true
    public var removeInactive = false
    public var theme: GraphTheme = .standard
    public var miniOpacity = 0.9
    /// Notifications are held back until this time (seconds since 1970); alerts still go to the list.
    public var snoozeUntil: Double = 0
    public init() {}
    public func monitor(_ k: TrafficAlertKind) -> Bool { monitors[k.rawValue] ?? k.defaultOn }
    public static let snoozeLength: Double = 24 * 3600
    public func snoozed(at now: Date) -> Bool { now.timeIntervalSince1970 < snoozeUntil }

    public enum GraphTheme: String, Codable, CaseIterable, Sendable {
        case standard, contrast, mono
        public var title: String { self == .standard ? L("Standard") : self == .contrast ? L("High contrast") : L("Monochrome") }
    }
    enum CodingKeys: String, CodingKey { case recordInBackground, reverseDNS, units, markIdle, monitors, notifications, dataPlan, incognito, incognitoApps, removeUninstalled, removeInactive, theme, miniOpacity, snoozeUntil }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let x = TrafficSettings()
        recordInBackground = (try? c.decode(Bool.self, forKey: .recordInBackground)) ?? x.recordInBackground
        reverseDNS = (try? c.decode(Bool.self, forKey: .reverseDNS)) ?? x.reverseDNS
        units = (try? c.decode(TrafficFormat.Units.self, forKey: .units)) ?? x.units
        markIdle = (try? c.decode(Bool.self, forKey: .markIdle)) ?? x.markIdle
        monitors = (try? c.decode([String: Bool].self, forKey: .monitors)) ?? x.monitors
        notifications = (try? c.decode(Bool.self, forKey: .notifications)) ?? x.notifications
        dataPlan = (try? c.decode(DataPlan.self, forKey: .dataPlan)) ?? x.dataPlan
        incognito = (try? c.decode(Bool.self, forKey: .incognito)) ?? x.incognito
        incognitoApps = (try? c.decode([String].self, forKey: .incognitoApps)) ?? x.incognitoApps
        removeUninstalled = (try? c.decode(Bool.self, forKey: .removeUninstalled)) ?? x.removeUninstalled
        removeInactive = (try? c.decode(Bool.self, forKey: .removeInactive)) ?? x.removeInactive
        theme = (try? c.decode(GraphTheme.self, forKey: .theme)) ?? x.theme
        miniOpacity = (try? c.decode(Double.self, forKey: .miniOpacity)) ?? x.miniOpacity
        snoozeUntil = (try? c.decode(Double.self, forKey: .snoozeUntil)) ?? x.snoozeUntil
    }
}

public struct DNSSettings: Codable, Equatable, Sendable {
    public var servers: [DNSServer] = DNSList.builtIn
    public var useIPv6 = false
    public var flushOnChange = true
    public var routerFallback = true
    public var timeoutMs = 500
    public var rankPairs = false
    public var testName = "www.apple.com"
    public var keepSorted = true
    public var lookupLinks: [String] = DNSLinks.defaults
    public var applyAtLogin = false
    /// A server id from the list, or "automatic".
    public var loginServer = "automatic"
    /// Empty = every switched-on network service.
    public var service = ""
    /// Groups the user added, in order.
    public var groups: [String] = []
    /// Server ids left out of the speed test (unmarked).
    public var skipTest: [String] = []
    public init() {}
    enum CodingKeys: String, CodingKey { case servers, useIPv6, flushOnChange, routerFallback, timeoutMs, rankPairs, testName, keepSorted, lookupLinks, applyAtLogin, loginServer, service, groups, skipTest }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let x = DNSSettings()
        servers = (try? c.decode([DNSServer].self, forKey: .servers)) ?? x.servers
        useIPv6 = (try? c.decode(Bool.self, forKey: .useIPv6)) ?? x.useIPv6
        flushOnChange = (try? c.decode(Bool.self, forKey: .flushOnChange)) ?? x.flushOnChange
        routerFallback = (try? c.decode(Bool.self, forKey: .routerFallback)) ?? x.routerFallback
        timeoutMs = max(1, min(5000, (try? c.decode(Int.self, forKey: .timeoutMs)) ?? x.timeoutMs))
        rankPairs = (try? c.decode(Bool.self, forKey: .rankPairs)) ?? x.rankPairs
        testName = (try? c.decode(String.self, forKey: .testName)) ?? x.testName
        keepSorted = (try? c.decode(Bool.self, forKey: .keepSorted)) ?? x.keepSorted
        lookupLinks = (try? c.decode([String].self, forKey: .lookupLinks)) ?? x.lookupLinks
        applyAtLogin = (try? c.decode(Bool.self, forKey: .applyAtLogin)) ?? x.applyAtLogin
        loginServer = (try? c.decode(String.self, forKey: .loginServer)) ?? x.loginServer
        service = (try? c.decode(String.self, forKey: .service)) ?? x.service
        groups = (try? c.decode([String].self, forKey: .groups)) ?? x.groups
        skipTest = (try? c.decode([String].self, forKey: .skipTest)) ?? x.skipTest
    }
}

/// Bookkeeping kept between runs (not backed up).
public struct NetworkState: Codable, Equatable, Sendable {
    /// Network service → its servers before the first change (empty list = automatic).
    public var dnsBackups: [String: [String]] = [:]
    public var lastLoginApply: Date?
    public var dataPlanWarned: Date?
    public var trafficFirstRun = true
    public var hostsEditorOpen = false
    public var shownLongLineTip: [String] = []
    /// Devices seen in the ARP cache (MAC → address), the router's hardware address, and app version stamps.
    public var knownDevices: [String: String] = [:]
    public var routerMAC = ""
    public var appStamps: [String: String] = [:]
    public init() {}
    enum CodingKeys: String, CodingKey { case dnsBackups, lastLoginApply, dataPlanWarned, trafficFirstRun, hostsEditorOpen, shownLongLineTip, knownDevices, routerMAC, appStamps }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        dnsBackups = (try? c.decode([String: [String]].self, forKey: .dnsBackups)) ?? [:]
        lastLoginApply = try? c.decode(Date.self, forKey: .lastLoginApply)
        dataPlanWarned = try? c.decode(Date.self, forKey: .dataPlanWarned)
        trafficFirstRun = (try? c.decode(Bool.self, forKey: .trafficFirstRun)) ?? true
        hostsEditorOpen = (try? c.decode(Bool.self, forKey: .hostsEditorOpen)) ?? false
        shownLongLineTip = (try? c.decode([String].self, forKey: .shownLongLineTip)) ?? []
        knownDevices = (try? c.decode([String: String].self, forKey: .knownDevices)) ?? [:]
        routerMAC = (try? c.decode(String.self, forKey: .routerMAC)) ?? ""
        appStamps = (try? c.decode([String: String].self, forKey: .appStamps)) ?? [:]
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(dnsBackups, forKey: .dnsBackups)
        try c.encode(lastLoginApply, forKey: .lastLoginApply)
        try c.encode(dataPlanWarned, forKey: .dataPlanWarned)
        try c.encode(trafficFirstRun, forKey: .trafficFirstRun)
        try c.encode(hostsEditorOpen, forKey: .hostsEditorOpen)
        try c.encode(shownLongLineTip, forKey: .shownLongLineTip)
        try c.encode(knownDevices, forKey: .knownDevices)
        try c.encode(routerMAC, forKey: .routerMAC)
        try c.encode(appStamps, forKey: .appStamps)
    }
    public static func decode(_ d: Data?) -> NetworkState {
        guard let d else { return NetworkState() }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(NetworkState.self, from: d)) ?? NetworkState()
    }
    public func encoded() -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; e.dateEncodingStrategy = .iso8601
        return (try? e.encode(self)) ?? Data()
    }
}

/// Command line: `run network …`.
public enum NetworkCLI {
    public static let actions: [CLIAction] = [
        CLIAction("hosts", arguments: "[--file path] [--duplicates] [--check]", summary: L("List the hosts file's entries (or check it for problems).")),
        CLIAction("profiles", arguments: "", summary: L("List the hosts profiles and which one is active.")),
        CLIAction("activate", arguments: "<profile name>", summary: L("Make a hosts profile the system hosts file (asks for the password).")),
        CLIAction("scan", arguments: "<addresses>|--file path|--random base/mask count [--ports list] [-o file] [--append] [-q]", summary: L("Scan addresses on your network and print or save the results.")),
        CLIAction("dns", arguments: "list | current | apply <server name>|automatic [--service name]", summary: L("List DNS servers, show the current ones, or switch (asks for the password).")),
        CLIAction("open", arguments: "hosts|scanner|traffic|dns", summary: L("Open a Network Tools window.")),
    ]

    public struct ScanRequest: Equatable, Sendable {
        public enum Source: Equatable, Sendable { case range(String), file(String), random(base: String, prefix: Int, count: Int) }
        public var source: Source
        public var ports: String?
        public var output: String?
        public var append = false
        public var quiet = false
    }

    public struct Failure: Error, LocalizedError, Equatable {
        public var message: String
        public var errorDescription: String? { message }
    }

    /// One source only; `-o` alone starts the scan; `-q` prints only "Saved results to <file>".
    public static func parseScan(_ args: [String]) throws -> ScanRequest {
        var source: ScanRequest.Source?
        var r = ScanRequest(source: .range(""))
        var i = 0
        func value(_ what: String) throws -> String {
            i += 1
            guard i < args.count else { throw Failure(message: Lf(L("%@ needs a value."), what)) }
            return args[i]
        }
        func set(_ s: ScanRequest.Source) throws {
            if source != nil { throw Failure(message: L("Give one source only: addresses, --file or --random.")) }
            source = s
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--file", "-f": try set(.file(try value(a)))
            case "--random":
                let spec = try value(a)
                let parts = spec.split(separator: "/")
                guard parts.count == 2, let p = AddressRanges.prefix(String(parts[1])) else { throw Failure(message: L("--random needs base/mask, for example 192.168.1.0/24.")) }
                let countText = try value("--random")
                guard let n = Int(countText), n > 0 else { throw Failure(message: L("--random needs a count after the base/mask.")) }
                try set(.random(base: String(parts[0]), prefix: p, count: n))
            case "--ports", "-p": r.ports = try value(a)
            case "-o", "--output": r.output = try value(a)
            case "--append", "-a": r.append = true
            case "-q", "--quiet": r.quiet = true
            default:
                if a.hasPrefix("-") { throw Failure(message: Lf(L("Unknown option: %@"), a)) }
                if case .range(let old)? = source { source = .range(old + "," + a) } else { try set(.range(a)) }
            }
            i += 1
        }
        guard let s = source else { throw Failure(message: L("Say what to scan: addresses (192.168.1.1-254), --file path or --random base/mask count.")) }
        r.source = s
        return r
    }
}
