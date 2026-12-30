import AppKit
import SwiftUI
import ToolboxCore

/// Disk Space's page below the tool's switch. Settings apply at once.
struct DiskSettingsPage: View {
    @ObservedObject var tool: DiskTool

    func sp<T>(_ kp: WritableKeyPath<SpaceSettings, T>) -> Binding<T> { Binding(get: { tool.settings.space[keyPath: kp] }, set: { v in tool.update { $0.space[keyPath: kp] = v } }) }
    func mp<T>(_ kp: WritableKeyPath<MapOptions, T>) -> Binding<T> { Binding(get: { tool.settings.space.map[keyPath: kp] }, set: { v in tool.update { $0.space.map[keyPath: kp] = v } }) }
    func dp<T>(_ kp: WritableKeyPath<DupSettings, T>) -> Binding<T> { Binding(get: { tool.settings.duplicates[keyPath: kp] }, set: { v in tool.update { $0.duplicates[keyPath: kp] = v } }) }
    func cp<T>(_ kp: WritableKeyPath<CleanerSettings, T>) -> Binding<T> { Binding(get: { tool.settings.cleaner[keyPath: kp] }, set: { v in tool.update { $0.cleaner[keyPath: kp] = v } }) }
    func up<T>(_ kp: WritableKeyPath<UninstallerSettings, T>) -> Binding<T> { Binding(get: { tool.settings.uninstaller[keyPath: kp] }, set: { v in tool.update { $0.uninstaller[keyPath: kp] = v } }) }
    func note(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WrapRow {
                Button(L("Open Space Map")) { tool.openSpace() }
                Button(L("Find Duplicates")) { tool.openDuplicates() }.disabled(!tool.partOn("duplicates"))
                Button(L("Open Cleaner")) { tool.openCleaner() }.disabled(!tool.partOn("cleaner"))
                Button(L("Uninstall Apps")) { tool.openUninstaller() }.disabled(!tool.partOn("uninstaller"))
            }
            if tool.state.freedTotal > 0 {
                Text(Lf(L("Freed so far with this tool: %@"), SizeText.format(tool.state.freedTotal, style: tool.settings.space.sizeStyle))).font(.callout)
            }
            mapCard.anchor("disk.map")
            sizesCard.anchor("disk.sizes")
            treeCard.anchor("disk.tree")
            deletingCard.anchor("disk.deleting")
            filtersCard.anchor("disk.filters")
            scanningCard.anchor("disk.scanning")
            dupesCard.anchor("disk.duplicates")
            cleanerCard.anchor("disk.cleaner")
            uninstallerCard.anchor("disk.uninstaller")
        }
    }

    var mapCard: some View {
        Card(L("Space map"), symbol: "square.grid.3x3.square") {
            Picker(L("Show"), selection: mp(\.style)) { ForEach(MapOptions.Style.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("Colour by"), selection: mp(\.colouring)) { ForEach(MapColouring.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("Colours"), selection: mp(\.palette)) { ForEach(MapPalette.allCases, id: \.self) { Text($0.title).tag($0) } }
            Toggle(L("Folders as frames around their contents"), isOn: mp(\.nested))
            Toggle(L("Shaded tiles"), isOn: mp(\.cushion))
            Toggle(L("Names on large tiles"), isOn: mp(\.showNames))
            Toggle(L("Free space as a tile (whole disks)"), isOn: mp(\.showFreeSpace))
            Toggle(L("Show purgeable space as its own part of that tile"), isOn: mp(\.splitPurgeable)).greyed(!tool.settings.space.map.showFreeSpace)
            Toggle(L("Animate zooming in and out"), isOn: mp(\.animatedZoom))
            Slider(value: mp(\.minTileArea), in: 0...400) { Text(L("Detail")) } minimumValueLabel: { Text(L("More")).font(.caption) } maximumValueLabel: { Text(L("Fewer small tiles (faster)")).font(.caption) }
            Stepper(tool.settings.space.map.maxDepth == 0 ? L("Draw every level") : Lf(L("Draw down to level %d"), tool.settings.space.map.maxDepth),
                    value: mp(\.maxDepth), in: 0...12)
            Toggle(L("Grey instead of colours"), isOn: mp(\.greyscale))
            Picker(L("Layout"), selection: sp(\.panes)) { ForEach(SpaceSettings.Panes.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("Map place"), selection: sp(\.mapPlace)) { ForEach(SpaceSettings.MapPlace.allCases, id: \.self) { Text($0.title).tag($0) } }.greyed(tool.settings.space.panes == .tree)
            Stepper(Lf(L("Sunburst rings: %d"), tool.settings.space.map.sunburstRings), value: mp(\.sunburstRings), in: 2...12)
            HStack {
                Text(L("Exported picture size"))
                TextField("", value: sp(\.imageWidth), format: .number).frame(width: 70)
                Text("×")
                TextField("", value: sp(\.imageHeight), format: .number).frame(width: 70)
            }
        }
    }

    var sizesCard: some View {
        Card(L("Sizes"), symbol: "ruler") {
            Picker(L("Measure"), selection: mp(\.measure)) { ForEach(SizeMeasure.allCases, id: \.self) { Text($0.title).tag($0) } }
            note(L("Space on disk counts what files really take (clones and hard links once). Size in files is what their contents add up to."))
            Picker(L("Units"), selection: sp(\.sizeStyle)) {
                Text(L("Decimal (kB, as Finder)")).tag(SizeStyle.decimal); Text(L("Binary (KiB)")).tag(SizeStyle.binary); Text(L("JEDEC (KB = 1,024)")).tag(SizeStyle.jedec)
            }
            Picker(L("Show sizes in"), selection: sp(\.unit)) {
                Text(L("Automatic")).tag(ByteUnit.auto); Text(L("Bytes")).tag(ByteUnit.bytes); Text("KB").tag(ByteUnit.kb); Text("MB").tag(ByteUnit.mb); Text("GB").tag(ByteUnit.gb)
            }
        }
    }

    var treeCard: some View {
        Card(L("Folder tree"), symbol: "list.bullet.indent") {
            Toggle(L("Bars for each row's share"), isOn: sp(\.sizeBars))
            Toggle(L("Bold rows that take over a quarter of their folder"), isOn: sp(\.boldLarge))
            Toggle(L("Treat apps and other packages as files"), isOn: sp(\.packagesAsFiles))
            Stepper(tool.settings.space.looseFilesMinimum == 0 ? L("Never group a folder's files") : Lf(L("Group a folder's files when there are %d or more"), tool.settings.space.looseFilesMinimum),
                    value: sp(\.looseFilesMinimum), in: 0...1000, step: 10)
            Toggle(L("Double-click opens files"), isOn: sp(\.openOnDoubleClick))
            Picker(L("Tooltips"), selection: sp(\.tooltips)) { ForEach(SpaceSettings.Tooltips.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("Quick duplicates"), selection: sp(\.quickDuplicates)) {
                Text(L("Off")).tag(SpaceStats.QuickMode.off); Text(L("Same name and size")).tag(SpaceStats.QuickMode.nameSize)
                Text(L("Same name, size and date")).tag(SpaceStats.QuickMode.nameSizeDate)
            }
            note(L("Quick duplicates mark files that share a name and size with a +N badge; contents aren't compared. For a real comparison use Find Duplicates."))
            Toggle(L("Drag items out of the map and tree to Finder or other apps (copies them)"), isOn: sp(\.dragOut))
            Toggle(L("Dates in columns with the time"), isOn: sp(\.datesWithTime))
            note(L("Right-click the tree's column heads to choose more columns (files, folders, dates, kind, owner, permissions…)."))
            Stepper(tool.settings.space.largestLimit == 0 ? L("Largest Files lists every file (slow on big scans)") : Lf(L("Largest Files lists up to %d files"), tool.settings.space.largestLimit),
                    value: sp(\.largestLimit), in: 0...100_000, step: 500)
        }
    }

    var deletingCard: some View {
        Card(L("Deleting"), symbol: "trash") {
            Picker(L("Allow deleting"), selection: sp(\.deleteMode)) { ForEach(SpaceSettings.DeleteMode.allCases, id: \.self) { Text($0.title).tag($0) } }
            Toggle(L("Always ask before moving items to the Trash"), isOn: sp(\.alwaysConfirm)).greyed(tool.settings.space.deleteMode == .off)
            note(L("More than 10 items always ask. Items go to the Trash and Undo puts them back; deleting immediately is a separate, slower choice in the collector."))
            Toggle(L("Say how much was freed"), isOn: sp(\.freedMessage))
        }
    }

    var filtersCard: some View {
        Card(L("Filters"), symbol: "line.3.horizontal.decrease.circle") {
            Toggle(L("Start every scan with a filter"), isOn: sp(\.defaultFilterOn))
            Picker(L("Filter"), selection: sp(\.defaultFilter)) { ForEach(tool.settings.space.filters.all, id: \.id) { Text($0.name).tag($0.id) } }.greyed(!tool.settings.space.defaultFilterOn)
            note(L("Filters change what the map shows without scanning again. “No online-only cloud files” leaves out files that are in the cloud, not on this Mac."))
            Button(L("Edit Filters…")) { tool.openFilterEditor() }
        }
    }

    var scanningCard: some View {
        Card(L("Scanning"), symbol: "magnifyingglass") {
            Toggle(L("Pause while the Mac is busy"), isOn: Binding(get: { tool.settings.pauseWhenBusy }, set: { v in tool.update { $0.pauseWhenBusy = v } }))
            Toggle(L("Notice changes after a scan"), isOn: sp(\.watchForChanges))
            Toggle(L("Close older windows of the same place after a rescan"), isOn: sp(\.closeOldAfterRescan))
            Toggle(L("Show unreadable folders after a scan"), isOn: sp(\.showUnreadableAfterScan))
            Picker(L("Report paper"), selection: sp(\.reportPaper)) { Text("A4").tag(SpaceReport.Paper.a4); Text(L("US Letter")).tag(SpaceReport.Paper.letter) }
            Toggle(L("Reports include a picture of the map"), isOn: sp(\.reportWithMap))
            note(L("Scans run at low priority and never follow symbolic links or enter other disks. Scan as Administrator (in the map's menu) asks for your password and counts folders your account can't open."))
            Button(L("Reset Privacy Permissions…")) { tool.resetPrivacy() }
            note(L("Puts Full Disk Access, folder access and Automation for this app back to “never asked” (macOS asks again when needed)."))
        }
    }

    var dupesCard: some View {
        Card(L("Duplicates"), symbol: "doc.on.doc") {
            Picker(L("Marked copies"), selection: dp(\.removal)) { ForEach(DupSettings.Removal.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("Links"), selection: dp(\.linkKind)) { ForEach(DupSettings.LinkKind.allCases, id: \.self) { Text($0.title).tag($0) } }.greyed(tool.settings.duplicates.removal != .link)
            Toggle(L("Warn before marking every copy in a group"), isOn: dp(\.warnLastCopy))
            Toggle(L("Kept copies in bold"), isOn: dp(\.boldKept))
            Toggle(L("Reopen the last results"), isOn: dp(\.restoreSession))
            Toggle(L("Sounds when done"), isOn: dp(\.sounds))
            Toggle(L("Show values relative to the kept copy"), isOn: dp(\.deltaValues))
            Toggle(L("Preview pane under the results"), isOn: dp(\.detailsShown))
            Stepper(Lf(L("Ask before opening more than %d files"), tool.settings.duplicates.openManyThreshold), value: dp(\.openManyThreshold), in: 2...100)
            Picker(L("Kept copy colour"), selection: dp(\.keptColour)) { ForEach(DupColour.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("Difference colour"), selection: dp(\.diffColour)) { ForEach(DupColour.allCases, id: \.self) { Text($0.title).tag($0) } }
            LabeledSlider(title: L("Text size"), value: dp(\.textScale), range: 0.8...1.6, step: 0.1, format: "%.1f×")
            HStack {
                Text(L("Custom command"))
                TextField(L("e.g. open -a Preview %d %k"), text: dp(\.customCommand)).textFieldStyle(.roundedBorder)
            }
            note(L("Run on each selected duplicate from the results' right-click menu: %d is the duplicate, %k the kept copy."))
            DisclosureGroup(L("Keyboard shortcuts")) {
                ForEach(DupKeyCommands.list, id: \.0) { k in HStack { Text(k.0).monospaced().frame(width: 90, alignment: .leading); Text(k.1) }.font(.callout) }
            }
            note(KeepCriterion.defaultRuleText)
            if !tool.state.learning.rules.isEmpty {
                Text(L("Learned rules")).font(.subheadline.bold())
                ForEach(tool.state.learning.rules) { r in Text("• " + r.criterion.title).font(.callout) }
                Button(L("Forget Learned Rules")) { tool.state.learning = DupLearning(); tool.saveState() }
            }
            Button(L("Edit Exclusion Rules…")) { tool.openDuplicates(); tool.dupes.tab = .exclusions }.disabled(!tool.partOn("duplicates"))
            Divider()
            Text(L("Duplicate watcher")).font(.subheadline.bold())
            Toggle(L("Watch folders for new duplicates"), isOn: dp(\.watcherOn))
            Toggle(L("Notify when new duplicates turn up"), isOn: dp(\.watcherNotify)).greyed(!tool.settings.duplicates.watcherOn)
            Toggle(L("Show what it found in the menu bar menu"), isOn: dp(\.watcherInMenu)).greyed(!tool.settings.duplicates.watcherOn)
            TypedLinesField(title: L("Watched folders (one per line; empty = Downloads and Desktop)"), hint: "~/Downloads",
                            text: Binding(get: { tool.settings.duplicates.watcherFolders.joined(separator: "\n") },
                                          set: { v in tool.update { $0.duplicates.watcherFolders = v.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } }))
                .greyed(!tool.settings.duplicates.watcherOn)
            if !tool.watcher.status.isEmpty { note(tool.watcher.status) }
            note(L("Only exact copies are reported (similar files and folders are skipped to save energy). It runs while Grabwell Toolbox is open; turn on Open at Login in General to have it from the start."))
        }
    }

    var cleanerCard: some View {
        Card(L("Cleaner"), symbol: "sparkles") {
            Text(L("Junk categories")).font(.subheadline.bold())
            ForEach(JunkCategory.all) { c in
                Toggle(isOn: Binding(get: { tool.settings.cleaner.categories.contains(c.id) }, set: { v in tool.update { s in
                    if v { if !s.cleaner.categories.contains(c.id) { s.cleaner.categories.append(c.id) } } else { s.cleaner.categories.removeAll { $0 == c.id } } } })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.name + (c.needsAdmin ? " " + L("(asks for your password)") : "") + (c.reportOnly ? " " + L("(shown only)") : ""))
                        Text(c.reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Picker(L("Remind me to clean up"), selection: cp(\.reminder)) { ForEach(CleanupReminder.allCases, id: \.self) { Text($0.title).tag($0) } }
            Toggle(L("Offer to quit apps whose files are cleaned"), isOn: cp(\.quitAppsAsk))
            Toggle(L("Show suggestions"), isOn: cp(\.suggestions))
            Text(L("Overall check takes part")).font(.subheadline.bold())
            ForEach(OverallCheck.Module.allCases, id: \.self) { m in
                Toggle(m.title, isOn: Binding(get: { tool.settings.cleaner.checkModules.contains(m.rawValue) }, set: { v in tool.update { s in
                    if v { if !s.cleaner.checkModules.contains(m.rawValue) { s.cleaner.checkModules.append(m.rawValue) } } else { s.cleaner.checkModules.removeAll { $0 == m.rawValue } } } }))
            }
        }
    }

    var uninstallerCard: some View {
        Card(L("Uninstaller"), symbol: "trash.square") {
            Picker(L("Start with"), selection: up(\.startView)) { ForEach(UninstallerSettings.StartView.allCases, id: \.self) { Text($0.title).tag($0) } }
            Toggle(L("Protect open apps"), isOn: up(\.protectRunning))
            Toggle(L("Show protected apps in the list"), isOn: up(\.showProtected))
            Toggle(L("Warn before removing folders with your own files"), isOn: up(\.askUserData))
            Toggle(L("Warn when Full Disk Access is missing"), isOn: up(\.askFullDiskAccess))
            Toggle(L("Sounds when done"), isOn: up(\.sounds))
            TypedLinesField(title: L("Protected apps (bundle ids, one per line)"), hint: "com.example.App",
                            text: Binding(get: { tool.settings.uninstaller.protectedIDs.joined(separator: "\n") },
                                          set: { v in tool.update { $0.uninstaller.protectedIDs = v.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } }))
            note(L("The Trash watcher (a part of this tool, off by default) offers an app's leftovers when you drag the app to the Trash in Finder. It needs Full Disk Access to see the Trash."))
        }
    }
}
