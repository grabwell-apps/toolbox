import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// The DNS switcher: reads the current servers of each network service, switches them (one administrator prompt
/// per change, with the old servers kept so they can be put back), flushes the cache, and times servers on request.
final class DNSSession: ObservableObject {
    unowned let tool: NetworkTool

    @Published private(set) var services: [(name: String, enabled: Bool)] = []
    @Published private(set) var current: [String: [String]] = [:]
    @Published private(set) var router: String?
    @Published var selectedServer: String?
    @Published var customFirst = ""
    @Published var customSecond = ""
    @Published var status = ""
    @Published var statusIsError = false
    @Published private(set) var timings: [DNSTiming] = []
    @Published private(set) var testing = false
    @Published var showFastest = false
    @Published var showEditor = false
    @Published var editDraft: DNSServer?
    @Published var editError = ""

    private var testGeneration = 0
    private let queue = DispatchQueue(label: "network.dns", qos: .userInitiated, attributes: .concurrent)

    init(tool: NetworkTool) { self.tool = tool }

    var settings: DNSSettings { tool.settings.dns }
    var list: [DNSServer] { settings.keepSorted ? DNSList.sorted(settings.servers) : settings.servers }

    // MARK: Reading

    func refresh() {
        services = System.networkServices()
        var c: [String: [String]] = [:]
        for s in services where s.enabled { c[s.name] = System.dnsServers(s.name) }
        current = c
        router = System.router()
    }

    /// The services a change applies to: the chosen one, or every switched-on one.
    var targetServices: [String] {
        let on = services.filter(\.enabled).map(\.name)
        if !settings.service.isEmpty { return on.contains(settings.service) ? [settings.service] : [] }
        return on
    }

    /// "Automatic (from the router)" or the servers, and which list entry they match.
    func currentText(_ service: String) -> String {
        let s = current[service] ?? []
        if s.isEmpty { return router.map { Lf(L("Automatic (router %@)"), $0) } ?? L("Automatic") }
        if let m = matching(s) { return "\(m.name) – " + s.joined(separator: ", ") }
        return s.joined(separator: ", ")
    }

    func matching(_ servers: [String]) -> DNSServer? {
        let set = Set(servers.filter { $0 != router })
        guard !set.isEmpty else { return nil }
        return settings.servers.first { !Set($0.v4 + $0.v6).isDisjoint(with: set) && set.isSubset(of: Set($0.v4 + $0.v6)) }
    }

    var hasBackup: Bool { !tool.state.dnsBackups.isEmpty }

    // MARK: Switching

    /// Applies a choice to the target services with one administrator prompt. The first change to a service keeps
    /// its old servers so "Put Back" can restore them.
    @discardableResult
    func apply(_ choice: DNSChoice, title: String) -> Bool {
        if services.isEmpty { refresh() }
        let targets = targetServices
        guard !targets.isEmpty else { return fail(L("No switched-on network service to change. Check the service in Settings.")) }
        if case .servers(let l) = choice {
            if l.isEmpty { return fail(L("This server has no addresses for the chosen IP version.")) }
            if settings.useIPv6 && !System.hasIPv6() { return fail(L("This Mac has no IPv6 connection, so IPv6 servers wouldn't answer. Turn off IPv6 in Settings.")) }
        }
        let fallback = settings.routerFallback && !settings.useIPv6 ? router : nil
        let cmd = DNSCommands.set(choice, services: targets, router: fallback, flush: settings.flushOnChange)
        var backups = tool.state.dnsBackups
        for t in targets where backups[t] == nil { backups[t] = current[t] ?? System.dnsServers(t) }
        switch System.runAsAdmin(cmd, reason: Lf(L("Grabwell Toolbox wants to set the DNS servers to %@."), title)) {
        case .success:
            tool.state.dnsBackups = backups
            tool.saveState()
            refresh()
            status = Lf(L("DNS set to %@."), title); statusIsError = false
            return true
        case .failure(let e):
            return fail(Lf(L("DNS wasn't changed: %@"), e.message))
        }
    }

    @discardableResult
    private func fail(_ text: String) -> Bool { status = text; statusIsError = true; return false }

    func applyServer(_ s: DNSServer) {
        if s.retired, System.ask("network.dns.retired", title: Lf(L("“%@” no longer answers."), s.name), text: L("This service was closed. Set it anyway?"), buttons: [L("Cancel"), L("Set Anyway")]) != 1 { return }
        apply(.servers(s.addresses(ipv6: settings.useIPv6)), title: s.name)
    }

    func applyAutomatic() { apply(.automatic, title: L("automatic (from the router)")) }

    func applyCustom() {
        let a = customFirst.trimmingCharacters(in: .whitespaces), b = customSecond.trimmingCharacters(in: .whitespaces)
        if let p = DNSList.problem(a, ipv6: settings.useIPv6) { fail(p); return }
        if !b.isEmpty, let p = DNSList.problem(b, ipv6: settings.useIPv6) { fail(p); return }
        apply(.servers(b.isEmpty ? [a] : [a, b]), title: b.isEmpty ? a : "\(a), \(b)")
    }

    /// Puts back the servers each service had before the first change.
    func restore() {
        let backups = tool.state.dnsBackups
        guard !backups.isEmpty else { return }
        if services.isEmpty { refresh() }
        var parts: [String] = []
        for (service, servers) in backups.sorted(by: { $0.key < $1.key }) where services.contains(where: { $0.name == service }) {
            parts.append(DNSCommands.set(servers.isEmpty ? .automatic : .servers(servers), services: [service], router: nil, flush: false))
        }
        guard !parts.isEmpty else { tool.state.dnsBackups = [:]; tool.saveState(); fail(L("The services that were changed no longer exist.")); return }
        var cmd = parts.joined(separator: " && ")
        if settings.flushOnChange { cmd += " && { " + DNSCommands.flush + "; }" }
        switch System.runAsAdmin(cmd, reason: L("Grabwell Toolbox wants to put back the earlier DNS servers.")) {
        case .success:
            tool.state.dnsBackups = [:]; tool.saveState()
            refresh()
            status = L("The earlier DNS servers are back."); statusIsError = false
        case .failure(let e): fail(Lf(L("DNS wasn't changed: %@"), e.message))
        }
    }

    func flush() {
        switch System.runAsAdmin(DNSCommands.flush, reason: L("Grabwell Toolbox wants to clear the DNS cache.")) {
        case .success: status = L("DNS cache cleared."); statusIsError = false
        case .failure(let e): fail(Lf(L("The cache wasn't cleared: %@"), e.message))
        }
    }

    /// Command line and links: a server name from the list, or "automatic".
    func applyNamed(_ name: String, service: String?) throws {
        refresh()
        if let service {
            guard services.contains(where: { $0.name == service && $0.enabled }) else { throw ToolError(message: Lf(L("No switched-on network service is called “%@”."), service)) }
        }
        let oldService = settings.service
        if let service { tool.update { $0.dns.service = service } }
        defer { if service != nil { tool.update { $0.dns.service = oldService } } }
        let ok: Bool
        if name.lowercased() == "automatic" { ok = apply(.automatic, title: L("automatic (from the router)")) } else {
            guard let s = settings.servers.first(where: { $0.name.lowercased() == name.lowercased() || $0.id == name.lowercased() }) else {
                throw ToolError(message: Lf(L("No DNS server is called “%@”. See: dns list."), name))
            }
            ok = apply(.servers(s.addresses(ipv6: settings.useIPv6)), title: s.name)
        }
        if !ok { throw ToolError(message: status) }
    }

    /// Opt-in: sets the chosen server once each time the app starts at login.
    func applyAtLoginIfDue(now: Date = Date()) {
        guard settings.applyAtLogin else { return }
        if let last = tool.state.lastLoginApply, now.timeIntervalSince(last) < 60 { return }
        tool.state.lastLoginApply = now; tool.saveState()
        refresh()
        if settings.loginServer == "automatic" { applyAutomatic() } else if let s = settings.servers.first(where: { $0.id == settings.loginServer }) {
            apply(.servers(s.addresses(ipv6: settings.useIPv6)), title: s.name)
        }
    }

    // MARK: Speed test

    /// Times every server in the list (only when the user asks): a few queries at a time, each with the timeout.
    func startTest() {
        guard !testing else { return }
        let testable = list.filter { !$0.retired && !$0.addresses(ipv6: settings.useIPv6).isEmpty }
        guard !testable.isEmpty else { fail(L("No servers to test.")); return }
        let servers = testable.filter { isMarked($0.id) }
        guard !servers.isEmpty else { showFastest = true; fail(L("Mark at least one server to test.")); return }
        if settings.useIPv6 && !System.hasIPv6() { fail(L("This Mac has no IPv6 connection, so IPv6 servers can't be tested.")); return }
        testing = true
        showFastest = true
        testGeneration += 1
        let gen = testGeneration
        timings = servers.map { DNSTiming(server: $0) }
        let name = settings.testName.isEmpty ? "www.apple.com" : settings.testName
        let ipv6 = settings.useIPv6, timeout = settings.timeoutMs
        status = L("Testing DNS servers…"); statusIsError = false
        let gate = DispatchSemaphore(value: 4)
        let group = DispatchGroup()
        for (i, s) in servers.enumerated() {
            let addrs = s.addresses(ipv6: ipv6)
            let work = { [weak self] in
                guard let self, self.testGeneration == gen else { return }
                let a = System.dnsQuery(addrs[0], name: name, ipv6: ipv6, timeoutMs: timeout)
                let b: DNSTiming.Outcome = addrs.count > 1 ? System.dnsQuery(addrs[1], name: name, ipv6: ipv6, timeoutMs: timeout) : .unreachable
                let onMain = {
                    guard self.testGeneration == gen, i < self.timings.count else { return }
                    self.timings[i].first = a
                    self.timings[i].second = b
                }
                if System.selfTest { onMain() } else { DispatchQueue.main.async(execute: onMain) }
            }
            if System.selfTest { work() } else {
                group.enter()
                queue.async { gate.wait(); work(); gate.signal(); group.leave() }
            }
        }
        let done = { [weak self] in
            guard let self, self.testGeneration == gen else { return }
            self.testing = false
            if let best = self.ranked.first, best.score(pairs: self.settings.rankPairs) != nil {
                self.status = Lf(L("Fastest: %@."), best.server.name); self.statusIsError = false
            } else { self.fail(L("No server answered. Check the internet connection.")) }
        }
        if System.selfTest { done() } else { group.notify(queue: .main, execute: done) }
    }

    func stopTest() {
        guard testing else { return }
        testGeneration += 1
        testing = false
        status = L("Test stopped."); statusIsError = false
    }

    var ranked: [DNSTiming] { DNSTiming.ranked(timings, pairs: settings.rankPairs) }

    struct FastRow: Identifiable { let server: DNSServer; let timing: DNSTiming?; var id: String { server.id } }
    /// The speed test's table: tested servers fastest first, then the ones left out.
    var fastestRows: [FastRow] {
        let r = ranked
        let ids = Set(r.map(\.id))
        return r.map { FastRow(server: $0.server, timing: $0) }
            + list.filter { !$0.retired && !ids.contains($0.id) && !$0.addresses(ipv6: settings.useIPv6).isEmpty }.map { FastRow(server: $0, timing: nil) }
    }

    func applyFastest() {
        guard let best = ranked.first, best.score(pairs: settings.rankPairs) != nil else { return }
        applyServer(best.server)
    }

    /// Times one server (both addresses).
    func testOne(_ s: DNSServer) -> String {
        let name = settings.testName.isEmpty ? "www.apple.com" : settings.testName
        let addrs = s.addresses(ipv6: settings.useIPv6)
        guard !addrs.isEmpty else { return L("No addresses for this IP version.") }
        return addrs.map { "\($0): " + DNSTiming.text(System.dnsQuery($0, name: name, ipv6: settings.useIPv6, timeoutMs: settings.timeoutMs)) }.joined(separator: "\n")
    }

    // MARK: The list

    func newServer(group: String? = nil) {
        editError = ""
        var d = DNSServer(name: "", group: .custom, v4: ["", ""], v6: ["", ""])
        d.groupName = group
        editDraft = d
    }
    func edit(_ s: DNSServer) {
        editError = ""
        var d = s
        while d.v4.count < 2 { d.v4.append("") }
        while d.v6.count < 2 { d.v6.append("") }
        editDraft = d
    }

    /// Checks and saves the server being edited; false keeps the sheet open with the reason.
    @discardableResult
    func commitEdit() -> Bool {
        guard var d = editDraft else { return true }
        d.name = d.name.trimmingCharacters(in: .whitespaces)
        d.v4 = d.v4.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        d.v6 = d.v6.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if d.name.isEmpty { editError = L("Type a name."); return false }
        if settings.servers.contains(where: { $0.id != d.id && $0.name.lowercased() == d.name.lowercased() }) { editError = Lf(L("“%@” is already in the list."), d.name); return false }
        if d.v4.isEmpty && d.v6.isEmpty { editError = L("Type at least one server address."); return false }
        for a in d.v4 { if let p = DNSList.problem(a, ipv6: false) { editError = p; return false } }
        for a in d.v6 { if let p = DNSList.problem(a, ipv6: true) { editError = p; return false } }
        tool.update { s in
            if let i = s.dns.servers.firstIndex(where: { $0.id == d.id }) { s.dns.servers[i] = d } else { s.dns.servers.append(d) }
        }
        editDraft = nil
        return true
    }

    func remove(_ s: DNSServer) {
        if System.ask("network.dns.remove", title: Lf(L("Remove “%@” from the list?"), s.name), text: L("Built-in servers come back with Restore Built-in Servers."), buttons: [L("Remove"), L("Cancel")]) != 0 { return }
        tool.update { $0.dns.servers.removeAll { $0.id == s.id } }
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        tool.update { s in
            s.dns.keepSorted = false
            s.dns.servers.move(fromOffsets: fromOffsets, toOffset: toOffset)
        }
    }

    /// Puts back missing built-in servers (keeps the user's own).
    func restoreBuiltIn() {
        tool.update { s in for b in DNSList.builtIn where !s.dns.servers.contains(where: { $0.id == b.id }) { s.dns.servers.append(b) } }
        status = L("Built-in servers restored."); statusIsError = false
    }

    func exportList() {
        guard let url = System.chooseSaveURL(name: L("DNS servers") + ".txt", type: .plainText) else { return }
        do { try System.write(Data(DNSList.export(list).utf8), to: url); status = Lf(L("Saved %@."), url.lastPathComponent); statusIsError = false } catch {
            fail(Lf(L("Couldn't save: %@"), error.localizedDescription))
        }
    }

    func importList() {
        guard let url = System.chooseFiles(title: L("Import DNS Servers"), types: [.plainText], folders: false).first else { return }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let found = try DNSList.parse(text)
            var added = 0
            tool.update { s in
                for f in found where !s.dns.servers.contains(where: { $0.name.lowercased() == f.name.lowercased() }) { s.dns.servers.append(f); added += 1 }
            }
            status = Lf(L("Added %d servers (%d were already in the list)."), added, found.count - added); statusIsError = false
        } catch let e as DNSList.ImportError {
            fail(Lf(L("Couldn't import %@. %@"), url.lastPathComponent, e.errorDescription ?? ""))
        } catch {
            fail(Lf(L("Couldn't read %@: %@"), url.lastPathComponent, error.localizedDescription))
        }
    }

    func lookUp(_ address: String) {
        guard let t = settings.lookupLinks.first, let u = DNSLinks.url(t, address: address) else { return }
        System.open(u)
    }
}
