import AppKit
import SwiftUI
import ToolboxCore

/// The DNS switcher: current servers per network service, the server list grouped, typed servers, and the speed
/// test. Every change asks for the password once.
struct DNSView: View {
    @ObservedObject var session: DNSSession
    @ObservedObject var tool: NetworkTool
    init(session: DNSSession) { self.session = session; tool = session.tool }

    var body: some View {
        VStack(spacing: 0) {
            currentCard.padding(10)
            Divider()
            serverList
            Divider()
            customRow.padding(8)
            Divider()
            statusBar
        }
        .sheet(isPresented: $session.showFastest) { FastestSheet(session: session) }
        .sheet(item: $session.editDraft) { d in DNSServerSheet(session: session, draft: d) }
    }

    var currentCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("Now in use")).font(.headline)
                Spacer()
                Button { session.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help(L("Read again")).accessibilityLabel(L("Read again"))
            }
            let on = session.services.filter(\.enabled)
            if on.isEmpty { Text(L("No switched-on network service.")).foregroundStyle(.secondary) }
            ForEach(on, id: \.name) { s in
                HStack(alignment: .firstTextBaseline) {
                    Text(s.name).frame(width: 150, alignment: .leading).lineLimit(1)
                    Text(session.currentText(s.name)).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                    Spacer(minLength: 0)
                    if !tool.settings.dns.service.isEmpty && tool.settings.dns.service != s.name { Text(L("not changed")).font(.caption).foregroundStyle(.secondary) }
                }.font(.callout)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { serviceButtons }
                VStack(alignment: .leading, spacing: 6) { serviceButtons }
            }
        }
    }

    @ViewBuilder var serviceButtons: some View {
        Picker(L("Change"), selection: Binding(get: { tool.settings.dns.service }, set: { v in tool.update { $0.dns.service = v } })) {
            Text(L("All switched-on services")).tag("")
            ForEach(session.services.filter(\.enabled), id: \.name) { Text($0.name).tag($0.name) }
        }.fixedSize()
        Spacer(minLength: 4)
        HStack(spacing: 6) {
            Button(L("Automatic")) { session.applyAutomatic() }.help(L("Use the servers your router hands out"))
            Button(L("Put Back")) { session.restore() }.disabled(!session.hasBackup).help(L("The servers each service had before the first change"))
            Button(L("Clear Cache")) { session.flush() }
        }.fixedSize()
    }

    var serverList: some View {
        let list = session.list
        let sections = DNSList.sections(list, userGroups: tool.settings.dns.groups)
        return List(selection: $session.selectedServer) {
            ForEach(sections, id: \.self) { key in
                Section {
                    ForEach(list.filter { $0.sectionKey == key }) { s in row(s).tag(s.id).contextMenu { menu(s) } }
                        .onMove { from, to in session.move(section: key, from: from, to: to) }
                    if key.hasPrefix("g:") && !list.contains(where: { $0.sectionKey == key }) {
                        Text(L("No servers yet: use Add Server, or Edit to move one here.")).font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    HStack {
                        Text(DNSList.sectionTitle(key))
                        Spacer()
                        if key.hasPrefix("g:") {
                            Menu {
                                Button(L("Add Server to This Group…")) { session.newServer(group: String(key.dropFirst(2))) }
                                Button(L("Delete Group…")) { session.deleteGroup(String(key.dropFirst(2))) }
                            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel(L("Group"))
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
        .overlay { if list.isEmpty { EmptyState(symbol: "server.rack", title: L("No servers"), detail: L("Restore the built-in servers or add your own.")) } }
    }

    func row(_ s: DNSServer) -> some View {
        let inUse = session.current.values.contains { list in !list.isEmpty && session.matching(list)?.id == s.id }
        return HStack(spacing: 8) {
            Image(systemName: inUse ? "checkmark.circle.fill" : "circle").foregroundStyle(inUse ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.name).strikethrough(s.retired)
                Text(s.addresses(ipv6: tool.settings.dns.useIPv6).joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            if let t = session.timings.first(where: { $0.id == s.id }), let score = t.score(pairs: tool.settings.dns.rankPairs) {
                Text(Lf(L("%.0f ms"), score)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Button(L("Use")) { session.applyServer(s) }.disabled(s.addresses(ipv6: tool.settings.dns.useIPv6).isEmpty)
        }
        .help(s.retired ? L("This service was closed and no longer answers.") : s.name)
    }

    @ViewBuilder func menu(_ s: DNSServer) -> some View {
        Button(L("Use")) { session.applyServer(s) }
        Button(L("Edit…")) { session.edit(s) }
        Button(L("Copy Addresses")) { System.copy(s.addresses(ipv6: tool.settings.dns.useIPv6).joined(separator: "\n")) }
        if let a = s.addresses(ipv6: tool.settings.dns.useIPv6).first { Button(L("Look Up Online")) { session.lookUp(a) } }
        Divider()
        Button(L("Remove…")) { session.remove(s) }
    }

    var customRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { customFields; Spacer(minLength: 4); listButtons }
            VStack(alignment: .leading, spacing: 6) { HStack(spacing: 8) { customFields }; HStack { Spacer(); listButtons } }
        }.fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder var customFields: some View {
        Text(L("Servers:"))
        TextField(L("Preferred"), text: $session.customFirst, prompt: Text(tool.settings.dns.useIPv6 ? "2606:4700:4700::1111" : "1.1.1.1")).textFieldStyle(.roundedBorder).frame(minWidth: 110, maxWidth: 170)
        TextField(L("Alternate"), text: $session.customSecond, prompt: Text(L("Optional"))).textFieldStyle(.roundedBorder).frame(minWidth: 110, maxWidth: 170)
        Button(L("Use")) { session.applyCustom() }.disabled(session.customFirst.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var listButtons: some View {
        HStack(spacing: 6) {
            Button(L("Find the Fastest…")) { session.startTest() }.disabled(session.testing)
            Menu {
                Button(L("Add Server…")) { session.newServer() }
                Button(L("Add Group…")) { session.addGroup() }
                if !tool.settings.dns.groups.isEmpty {
                    Menu(L("Delete Group")) { ForEach(tool.settings.dns.groups, id: \.self) { g in Button(g + "…") { session.deleteGroup(g) } } }
                }
                Button(L("Import…")) { session.importList() }
                Button(L("Export…")) { session.exportList() }
                Divider()
                Button(L("Restore Built-in Servers")) { session.restoreBuiltIn() }
                Toggle(L("Keep Sorted"), isOn: Binding(get: { tool.settings.dns.keepSorted }, set: { v in tool.update { $0.dns.keepSorted = v } }))
                Toggle(L("Use IPv6 Servers"), isOn: Binding(get: { tool.settings.dns.useIPv6 }, set: { v in tool.update { $0.dns.useIPv6 = v } }))
                Divider()
                Button(L("Open Network Settings")) { System.openSettingsPane("com.apple.Network-Settings.extension") }
                Button(L("DNS Settings…")) { tool.controller?.openSettings("network") }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel(L("More"))
        }.fixedSize()
    }

    var statusBar: some View {
        HStack(spacing: 8) {
            if session.testing { ProgressView().controlSize(.small) }
            if session.statusIsError { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            Text(session.status.isEmpty ? L("Changing servers asks for your password once.") : session.status).lineLimit(2).foregroundStyle(session.status.isEmpty ? .secondary : .primary)
            Spacer()
        }.font(.callout).padding(.horizontal, 10).padding(.vertical, 5)
    }
}

/// The speed test's results, fastest first.
struct FastestSheet: View {
    @ObservedObject var session: DNSSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let pairs = session.settings.rankPairs
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("Fastest DNS Servers")).font(.headline)
                Spacer()
                if session.testing { ProgressView().controlSize(.small) }
            }
            Text(Lf(L("Each server is asked for %@ (timeout %d ms)."), session.settings.testName, session.settings.timeoutMs)).font(.callout).foregroundStyle(.secondary)
            Table(session.fastestRows) {
                TableColumn(L("Test")) { r in
                    Toggle("", isOn: Binding(get: { session.isMarked(r.id) }, set: { session.setMarked(r.id, $0) })).labelsHidden().toggleStyle(.checkbox).accessibilityLabel(Lf(L("Test %@"), r.server.name))
                }.width(36)
                TableColumn(L("Server")) { r in Text(r.server.name).foregroundStyle(r.timing == nil ? .secondary : .primary) }
                TableColumn(L("Preferred")) { r in Text(r.timing.map { DNSTiming.text($0.first) } ?? L("Not tested")).monospacedDigit() }.width(110)
                TableColumn(L("Alternate")) { r in Text(r.timing.map { DNSTiming.text($0.second) } ?? "").monospacedDigit() }.width(110)
                TableColumn(pairs ? L("Both (average)") : L("Ranked by")) { r in Text(r.timing?.score(pairs: pairs).map { Lf(L("%.0f ms"), $0) } ?? "–").monospacedDigit() }.width(100)
            }
            .frame(minHeight: 220)
            HStack {
                Button(L("Mark All")) { session.markAll(true) }
                Button(L("Mark None")) { session.markAll(false) }
                Spacer()
                Text(Lf(L("%d of %d marked"), session.fastestRows.filter { session.isMarked($0.id) }.count, session.fastestRows.count)).font(.caption).foregroundStyle(.secondary)
            }.disabled(session.testing)
            Toggle(L("Rank by both servers (average)"), isOn: Binding(get: { session.settings.rankPairs }, set: { v in session.tool.update { $0.dns.rankPairs = v } })).toggleStyle(.checkbox)
            HStack {
                if session.testing { Button(L("Stop")) { session.stopTest() } } else { Button(L("Test Again")) { session.startTest() } }
                Spacer()
                Button(L("Close")) { session.stopTest(); session.showFastest = false; dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Use the Fastest")) { session.applyFastest(); session.showFastest = false; dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(session.testing || session.ranked.first?.score(pairs: pairs) == nil)
            }
        }.padding(16).frame(minWidth: 540, idealWidth: 600, minHeight: 380)
    }
}

struct DNSServerSheet: View {
    @ObservedObject var session: DNSSession
    @State var draft: DNSServer
    @Environment(\.dismiss) private var dismiss

    init(session: DNSSession, draft: DNSServer) { self.session = session; _draft = State(initialValue: draft) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(session.settings.servers.contains { $0.id == draft.id } ? L("Edit Server") : L("Add Server")).font(.headline)
            TextField(L("Name"), text: $draft.name).textFieldStyle(.roundedBorder)
            Picker(L("Group"), selection: Binding(get: { draft.group == .custom ? (draft.groupName.map { "g:" + $0 } ?? DNSGroup.custom.rawValue) : draft.group.rawValue },
                                                   set: { v in if v.hasPrefix("g:") { draft.group = .custom; draft.groupName = String(v.dropFirst(2)) } else { draft.group = DNSGroup(rawValue: v) ?? .custom; draft.groupName = nil } })) {
                ForEach([DNSGroup.general, .family, .secure], id: \.self) { Text($0.title).tag($0.rawValue) }
                ForEach(session.settings.groups, id: \.self) { Text($0).tag("g:" + $0) }
                Text(DNSGroup.custom.title).tag(DNSGroup.custom.rawValue)
            }
            Text(L("IPv4")).font(.subheadline)
            HStack { TextField(L("Preferred"), text: $draft.v4[0]).textFieldStyle(.roundedBorder); TextField(L("Alternate"), text: $draft.v4[1]).textFieldStyle(.roundedBorder) }
            Text(L("IPv6")).font(.subheadline)
            HStack { TextField(L("Preferred"), text: $draft.v6[0]).textFieldStyle(.roundedBorder); TextField(L("Alternate"), text: $draft.v6[1]).textFieldStyle(.roundedBorder) }
            if !session.editError.isEmpty { Text(session.editError).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button(L("Cancel")) { session.editDraft = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) { session.editDraft = draft; if session.commitEdit() { dismiss() } }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 420)
    }
}
