import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ToolboxCore

/// System Diagnostics' page below the tool's switch. Settings apply at once.
struct DiagSettingsPage: View {
    @ObservedObject var tool: DiagTool
    @State private var vtKey = ""

    func b<T>(_ kp: WritableKeyPath<DiagSettings, T>) -> Binding<T> { Binding(get: { tool.settings[keyPath: kp] }, set: { v in tool.update { $0[keyPath: kp] = v } }) }
    func note(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WrapRow {
                Button(L("Processes")) { tool.openProcesses() }.disabled(!tool.partOn("processes"))
                Button(L("What's Using This")) { tool.chooseAndOpenLocks() }.disabled(!tool.partOn("locks"))
                Button(L("Connections")) { tool.openConnections() }.disabled(!tool.partOn("connections"))
                Button(L("Launch Items")) { tool.openLaunchItems() }.disabled(!tool.partOn("launchitems"))
                Button(L("Drive Health")) { tool.openDrives() }.disabled(!tool.partOn("drives"))
                Button(L("System Information")) { tool.openInfo() }.disabled(!tool.partOn("hardware"))
                Button(L("USB Devices")) { tool.openUSB() }.disabled(!tool.partOn("usb"))
            }
            processesCard.anchor("system.processes").greyed(!tool.partOn("processes"))
            locksCard.anchor("system.locks").greyed(!tool.partOn("locks"))
            connectionsCard.anchor("system.connections").greyed(!tool.partOn("connections"))
            launchCard.anchor("system.launch").greyed(!tool.partOn("launchitems"))
            drivesCard.anchor("system.drives").greyed(!tool.partOn("drives"))
            sensorsCard.anchor("system.sensors").greyed(!tool.partOn("hardware"))
            usbCard.anchor("system.usb").greyed(!tool.partOn("usb"))
            monitorCard.anchor("system.monitor").greyed(!tool.partOn("monitor"))
            extrasCard.anchor("system.extras")
            alertsCard.anchor("system.alerts")
        }
    }

    var processesCard: some View {
        Card(L("Processes"), symbol: "list.bullet.rectangle") {
            Picker(L("Refresh every"), selection: b(\.processes.interval)) { ForEach(ProcessSettings.intervals, id: \.self) { Text(Lf(L("%@ s"), DiagFormat.plain($0))).tag($0) } }
            Picker(L("Highlight new and exited processes for"), selection: b(\.processes.highlightSeconds)) { ForEach([1.0, 2, 3, 5, 10], id: \.self) { Text(Lf(L("%@ s"), DiagFormat.plain($0))).tag($0) } }
            Toggle(L("Ask before quitting a process"), isOn: b(\.processes.confirmQuit))
            note(L("Force Quit and ending other users' or system processes always ask."))
            Toggle(L("Colour rows by kind"), isOn: b(\.processes.colours))
            Toggle(L("Shade numbers by size (heatmap)"), isOn: b(\.processes.heatmap))
            Toggle(L("Verify code signatures (Verified Signer column)"), isOn: b(\.processes.verifySignatures))
            Toggle(L("Group helper processes under their app"), isOn: b(\.processes.groupHelpers))
            Text(L("Status bar shows"))
            WrapRow {
                ForEach(ProcessSettings.StatusItem.allCases, id: \.self) { s in
                    Toggle(s.title, isOn: Binding(get: { tool.settings.processes.statusItems.contains(s) }, set: { on in tool.update { if on { $0.processes.statusItems.append(s) } else { $0.processes.statusItems.removeAll { $0 == s } } } })).toggleStyle(.checkbox).fixedSize()
                }
            }
        }
    }

    var locksCard: some View {
        Card(L("What's using this"), symbol: "lock.doc") {
            Toggle(L("Don't ask before ending my own processes"), isOn: b(\.locks.skipConfirmOwn))
            note(L("Other users', system and unknown-owner processes always ask."))
            note(L("In Finder: right-click files or folders and choose What's Using This? (turn the item on in File Tools › Finder menu)."))
        }
    }

    var connectionsCard: some View {
        Card(L("Connections"), symbol: "network") {
            Toggle(L("Show host names"), isOn: b(\.connections.resolveNames))
            Picker(L("Refresh every"), selection: b(\.connections.interval)) { ForEach([0.5, 1.0, 2, 5, 10], id: \.self) { Text(Lf(L("%@ s"), DiagFormat.plain($0))).tag($0) } }
        }
    }

    var launchCard: some View {
        Card(L("Launch items"), symbol: "power") {
            Toggle(L("Hide Apple's own items"), isOn: b(\.launch.view.hideApple))
            Toggle(L("Only scan this user's places"), isOn: b(\.launch.onlyThisUser))
            Toggle(L("Verify code signatures"), isOn: b(\.launch.verifySignatures))
            Toggle(L("Work out file hashes (for compare and VirusTotal)"), isOn: b(\.launch.hashes))
            Toggle(L("Tell me when launch items change (while the app runs)"), isOn: b(\.launch.changeWatcher))
            Toggle(L("Keep earlier revisions when saving a task"), isOn: b(\.launch.keepRevisions))
            Stepper(Lf(L("Editor text size: %@"), DiagFormat.plain(tool.settings.launch.editorFontSize)), value: b(\.launch.editorFontSize), in: 9...24)
            Toggle(L("Background items: remember Include"), isOn: Binding(get: { tool.state.elevatedChoice == true }, set: { v in tool.state.elevatedChoice = v ? true : nil; tool.saveState() }))
            Divider()
            Toggle(L("Check items with VirusTotal"), isOn: Binding(get: { tool.settings.launch.virusTotal }, set: { v in
                if v {
                    let a = System.ask("diag.vt-consent", title: L("Send file hashes to VirusTotal?"), text: L("Only the SHA-256 hashes of non-Apple launch items are sent, with your own API key. Files are never uploaded unless you choose Submit."), buttons: [L("Turn On"), L("Cancel")], style: .informational)
                    if a != 0 { return }
                }
                tool.update { $0.launch.virusTotal = v }
            }))
            HStack {
                SecureField(System.keychainKey("virustotal") == nil ? L("VirusTotal API key") : L("Key saved — type to replace"), text: $vtKey).textFieldStyle(.roundedBorder)
                Button(L("Save Key")) { System.setKeychainKey("virustotal", vtKey); vtKey = "" }.disabled(vtKey.isEmpty)
                Button(L("Remove")) { System.setKeychainKey("virustotal", nil) }.disabled(System.keychainKey("virustotal") == nil)
            }.greyed(!tool.settings.launch.virusTotal)
            note(L("The key is kept in your keychain."))
        }
    }

    var drivesCard: some View {
        Card(L("Drive health"), symbol: "internaldrive") {
            Picker(L("Check in the background"), selection: b(\.drives.autoRefresh)) {
                ForEach(DriveSettings.refreshChoices, id: \.self) { m in Text(m == 0 ? L("Off") : m < 60 ? Lf(L("Every %d min"), m) : Lf(L("Every %d h"), m / 60)).tag(m) }
            }
            Picker(L("After a drive is attached or removed, rescan after"), selection: b(\.drives.detectDelay)) { ForEach(DriveSettings.delayChoices, id: \.self) { Text(Lf(L("%d s"), $0)).tag($0) } }
            Toggle(L("Notify on alarms"), isOn: b(\.drives.notify))
            Toggle(L("Play a sound on warnings"), isOn: b(\.drives.alarmSound))
            HStack {
                LabeledSlider(title: L("Volume"), value: Binding(get: { Double(tool.settings.drives.alarmVolume) }, set: { v in tool.update { $0.drives.alarmVolume = Int(v.rounded()) } }), range: 0...100)
                Button(tool.settings.drives.alarmSoundFile.isEmpty ? L("Choose Sound…") : (tool.settings.drives.alarmSoundFile as NSString).lastPathComponent) {
                    if let u = System.chooseFiles(title: L("Choose a sound"), types: [.audio], folders: false).first { tool.update { $0.drives.alarmSoundFile = u.path } }
                }.help(L("A sound file to play instead of the system alert"))
                if !tool.settings.drives.alarmSoundFile.isEmpty { Button(L("Use the System Alert")) { tool.update { $0.drives.alarmSoundFile = "" } } }
                Button(L("Test")) { System.playAlarmSound(file: tool.settings.drives.alarmSoundFile, volume: tool.settings.drives.alarmVolume) }
            }.greyed(!tool.settings.drives.alarmSound).anchor("system.drives.sound")
            Toggle(L("Open a mail message with each alarm"), isOn: b(\.drives.mailOnAlarm)).anchor("system.drives.mail")
            if tool.settings.drives.mailOnAlarm {
                TextField(L("To (addresses, comma-separated)"), text: b(\.drives.mailTo)).textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                note(L("The message opens in your mail app; nothing is sent until you send it."))
            }
            Picker(L("Drives shown at once"), selection: b(\.drives.shownCount)) { ForEach(DriveSettings.countChoices, id: \.self) { Text("\($0)").tag($0) } }
            Toggle(L("Include raw identify and health-log data in reports"), isOn: b(\.drives.rawDumps))
            Toggle(L("Hide drives without SMART"), isOn: b(\.drives.hideNoSMART))
            Toggle(L("Hide serial numbers"), isOn: b(\.hideSerials))
            Picker(L("Menu bar"), selection: b(\.drives.menuIcons)) { ForEach(DriveSettings.MenuIcons.allCases, id: \.self) { Text($0.title).tag($0) } }
            note(L("Default alarm temperatures: 60 °C for SSDs, 50 °C for hard disks (change per drive in the window). RAID sets are virtual disks and never listed; their member drives are."))
        }
    }

    var sensorsCard: some View {
        Card(L("Sensors"), symbol: "thermometer.medium") {
            Picker(L("Read every"), selection: b(\.sensors.interval)) { ForEach(SensorSettings.intervals, id: \.self) { Text(Lf(L("%@ s"), DiagFormat.plain($0))).tag($0) } }
            note(L("A sensor can have its own, slower period: the timer button beside it in System Information."))
            Picker(L("System Information opens at"), selection: b(\.infoStart)) { ForEach(DiagSettings.InfoStart.allCases, id: \.self) { Text($0.title).tag($0) } }.anchor("system.infostart")
            Toggle(L("Fahrenheit"), isOn: b(\.fahrenheit))
            Toggle(L("Log to a CSV file"), isOn: Binding(get: { tool.settings.sensors.logOn }, set: { v in
                if v && tool.settings.sensors.logFile.isEmpty { tool.info.chooseLogFile() } else { tool.update { $0.sensors.logOn = v } }
                tool.readings.setWanted("sensorlog", tool.settings.sensors.logOn)
            }))
            Picker(L("Log every"), selection: b(\.sensors.logInterval)) { ForEach([10, 30, 60, 300, 900], id: \.self) { Text(Lf(L("%d s"), $0)).tag($0) } }.greyed(!tool.settings.sensors.logOn)
            if !tool.settings.sensors.logFile.isEmpty { note(tool.settings.sensors.logFile) }
        }
    }

    var usbCard: some View {
        Card(L("USB devices"), symbol: "cable.connector") {
            Toggle(L("Notify when a device connects"), isOn: b(\.usb.notifyConnect))
            Toggle(L("Notify when a device disconnects"), isOn: b(\.usb.notifyDisconnect))
            Toggle(L("Open the list when a device connects"), isOn: b(\.usb.openOnConnect))
            Toggle(L("Device count in the menu bar"), isOn: b(\.usb.menuCount))
            TextField(L("Run when plugged in"), text: b(\.usb.onConnect)).textFieldStyle(.roundedBorder)
            TextField(L("Run when unplugged"), text: b(\.usb.onDisconnect)).textFieldStyle(.roundedBorder)
            note(Lf(L("Variables: %@"), USBCommand.variables.joined(separator: " ")))
        }
    }

    var monitorCard: some View {
        Card(L("Menu bar monitor"), symbol: "menubar.rectangle") {
            Toggle(L("Paused"), isOn: b(\.monitor.paused))
            Toggle(L("One combined item"), isOn: b(\.monitor.combined))
            Picker(L("Dock icon"), selection: b(\.monitor.dockGraph)) { ForEach(MonitorSettings.DockGraph.allCases, id: \.self) { Text($0.title).tag($0) } }
            ForEach(MonitorSettings.Module.allCases, id: \.self) { m in moduleRow(m) }
            note(Lf(L("Text tokens: %@"), MenuTemplate.tokens.map(\.0).joined(separator: " ")))
        }
    }

    var extrasCard: some View {
        Card(L("Floating monitors, overlay and sharing"), symbol: "macwindow.on.rectangle") {
            WrapRow {
                ForEach(FloatingMonitor.allCases, id: \.self) { f in
                    Toggle(f.title, isOn: Binding(get: { tool.extras.floating.contains(f) }, set: { _ in tool.extras.toggleFloating(f) })).toggleStyle(.button)
                }
            }
            Toggle(L("On-screen overlay over other apps (clicks pass through)"), isOn: b(\.extras.overlayOn))
            Group {
                Menu {
                    ForEach(OverlayItem.builtIn, id: \.id) { o in overlayToggle(o.id, o.title) }
                    if !tool.readings.sensors.isEmpty {
                        Divider()
                        ForEach(tool.readings.sensors.prefix(40), id: \.id) { sn in overlayToggle(sn.id, sn.name) }
                    }
                } label: {
                    Text(Lf(L("Overlay shows: %@"), tool.settings.extras.overlayItems.map { id in OverlayItem.title(id) { sid in tool.readings.sensors.first { $0.id == sid }?.name } }.joined(separator: ", ")))
                        .lineLimit(1).truncationMode(.tail)
                }.frame(maxWidth: 380, alignment: .leading)
                Picker(L("Corner"), selection: b(\.extras.overlayCorner)) { ForEach(DiagExtraSettings.Corner.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
                Picker(L("Opacity"), selection: b(\.extras.overlayOpacity)) { ForEach([1.0, 0.85, 0.7, 0.5], id: \.self) { Text("\(Int($0 * 100)) %").tag($0) } }.fixedSize()
                Picker(L("Text size"), selection: b(\.extras.overlaySize)) { ForEach([11.0, 13, 16, 20], id: \.self) { Text(DiagFormat.plain($0)).tag($0) } }.fixedSize()
            }.greyed(!tool.settings.extras.overlayOn)
            Toggle(L("Share readings in a file for other tools"), isOn: b(\.extras.shareFile))
            if tool.settings.extras.shareFile {
                HStack { note(tool.extras.shareURL.path); Button(L("Show in Finder")) { System.reveal(tool.extras.shareURL) }.controlSize(.small) }
            }
            Stepper(tool.settings.extras.bluetoothLow == 0 ? L("Never warn about Bluetooth batteries") : Lf(L("Warn when a Bluetooth device's battery is at %d%% or less"), tool.settings.extras.bluetoothLow),
                    value: b(\.extras.bluetoothLow), in: 0...50, step: 5)
            Divider()
            Text(L("Network meter (the monitor's Network popup)")).font(.subheadline)
            Picker(L("Look up the public address"), selection: b(\.extras.publicAddress)) { ForEach(DiagExtraSettings.PublicRefresh.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            note(L("The public address comes from ipinfo.io, which sees your address when asked. Off by default."))
            Toggle(L("Notify when the address, connection, Wi-Fi or VPN changes"), isOn: b(\.extras.meterNotices))
            HStack { Text(L("Connection check address")); TextField("", text: b(\.extras.connectivityHost)).textFieldStyle(.roundedBorder).frame(width: 140) }
            note(L("Wi-Fi network names need Location permission for the app (System Settings › Privacy & Security › Location Services)."))
            LocationPermissionRow()
        }
    }

    func overlayToggle(_ id: String, _ title: String) -> some View {
        Toggle(title, isOn: Binding(get: { tool.settings.extras.overlayItems.contains(id) }, set: { on in
            tool.update { if on { $0.extras.overlayItems.append(id) } else { $0.extras.overlayItems.removeAll { $0 == id } } }
        }))
    }

    func moduleRow(_ m: MonitorSettings.Module) -> some View {
        func mb<T>(_ kp: WritableKeyPath<MonitorSettings.ModuleSettings, T>) -> Binding<T> {
            Binding(get: { tool.settings.monitor.module(m)[keyPath: kp] }, set: { v in tool.update { var s = $0.monitor.module(m); s[keyPath: kp] = v; $0.monitor.modules[m.rawValue] = s } })
        }
        let on = tool.settings.monitor.module(m).on
        return VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: mb(\.on)) { Label(m.title, systemImage: m.symbol) }
            if on {
                ViewThatFits(in: .horizontal) {
                    HStack { style(mb); interval(mb); top(mb) }
                    VStack(alignment: .leading) { style(mb); interval(mb); top(mb) }
                }.padding(.leading, 22)
                TextField(L("Text"), text: mb(\.template)).textFieldStyle(.roundedBorder).padding(.leading, 22)
            }
        }
    }
    func style(_ mb: (WritableKeyPath<MonitorSettings.ModuleSettings, MonitorSettings.Style>) -> Binding<MonitorSettings.Style>) -> some View {
        Picker(L("Style"), selection: mb(\.style)) { ForEach(MonitorSettings.Style.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
    }
    func interval(_ mb: (WritableKeyPath<MonitorSettings.ModuleSettings, Double>) -> Binding<Double>) -> some View {
        Picker(L("Every"), selection: mb(\.interval)) { ForEach(MonitorSettings.intervals, id: \.self) { Text(Lf(L("%@ s"), DiagFormat.plain($0))).tag($0) } }.fixedSize()
    }
    func top(_ mb: (WritableKeyPath<MonitorSettings.ModuleSettings, Int>) -> Binding<Int>) -> some View {
        Picker(L("Top processes"), selection: mb(\.topCount)) { ForEach(MonitorSettings.topCounts, id: \.self) { Text("\($0)").tag($0) } }.fixedSize()
    }

    var alertsCard: some View {
        Card(L("Alerts"), symbol: "bell.badge") {
            note(L("An alert shows after two readings in a row past the limit, once until the value comes back; it's withdrawn then (unless kept) and when the app quits."))
            ForEach(tool.settings.alerts.indices, id: \.self) { i in alertRow(i) }
            WrapRow {
                Menu(L("Add Alert")) {
                    ForEach(AlertMetric.allCases, id: \.self) { m in Button(m.title) { tool.update { var r = AlertRule(metric: m, comparison: [.freeMemory, .diskFree, .battery].contains(m) ? .below : .above, value: m == .browserMemory ? 4 : 80); r.enabled = true; $0.alerts.append(r) } } }
                }.fixedSize()
                Button(L("Use Defaults")) { tool.update { $0.alerts = AlertRule.defaults } }
            }
            if !tool.state.alarmLog.isEmpty { note(Lf(L("Last alert: %@"), tool.state.alarmLog.last ?? "")) }
        }
    }

    func alertRow(_ i: Int) -> some View {
        func ab<T>(_ kp: WritableKeyPath<AlertRule, T>) -> Binding<T> {
            Binding(get: { tool.settings.alerts.indices.contains(i) ? tool.settings.alerts[i][keyPath: kp] : AlertRule.defaults[0][keyPath: kp] }, set: { v in tool.update { if $0.alerts.indices.contains(i) { $0.alerts[i][keyPath: kp] = v } } })
        }
        let r = tool.settings.alerts[i]
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle("", isOn: ab(\.enabled)).labelsHidden()
                Text(r.metric.title)
                Picker("", selection: ab(\.comparison)) { ForEach(AlertRule.Comparison.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
                TextField("", value: ab(\.value), format: .number).frame(width: 60)
                Spacer()
                Button { tool.update { $0.alerts.remove(at: i) } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).help(L("Remove"))
            }
            if r.enabled {
                WrapRow(spacing: 10) {
                    Stepper(Lf(L("for %d s"), r.seconds), value: ab(\.seconds), in: 0...3600, step: 10)
                    if r.metric == .battery { Picker("", selection: ab(\.charging)) { ForEach(AlertRule.Charging.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().fixedSize() }
                    Toggle(L("Sound"), isOn: ab(\.sound)).toggleStyle(.checkbox)
                    Toggle(L("Keep after recovery"), isOn: ab(\.keepAfterRecovery)).toggleStyle(.checkbox)
                }.padding(.leading, 22)
                if r.metric == .temperature {
                    Picker(L("Sensor"), selection: ab(\.sensor)) {
                        Text(L("The hottest")).tag("")
                        ForEach(tool.readings.sensors.filter { $0.kind == .temperature }) { s in Text(tool.settings.sensors.layout.names[s.id] ?? s.name).tag(s.id) }
                        if !r.sensor.isEmpty && !tool.readings.sensors.contains(where: { $0.id == r.sensor }) { Text(r.sensor).tag(r.sensor) }
                    }.fixedSize().padding(.leading, 22)
                }
                TextField(L("Own message (optional; $value is the reading)"), text: Binding(get: { r.customText ?? "" }, set: { v in tool.update { if $0.alerts.indices.contains(i) { $0.alerts[i].customText = v.isEmpty ? nil : v } } }))
                    .textFieldStyle(.roundedBorder).padding(.leading, 22)
                Toggle(L("Flash the menu bar"), isOn: Binding(get: { r.flash ?? false }, set: { v in tool.update { if $0.alerts.indices.contains(i) { $0.alerts[i].flash = v } } })).toggleStyle(.checkbox).padding(.leading, 22)
                TextField(L("Run a command (optional)"), text: ab(\.command)).textFieldStyle(.roundedBorder).padding(.leading, 22)
            }
        }
    }
}
