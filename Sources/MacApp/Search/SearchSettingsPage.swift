import AppKit
import SwiftUI
import ToolboxCore

/// File Search's page below the tool's switch. Settings apply at once.
struct SearchSettingsPage: View {
    @ObservedObject var tool: SearchTool
    @ObservedObject var model: AppModel
    @State private var newFolder = ""
    @State private var newExclusion = ""
    @State private var newPattern = ""

    func s<T>(_ kp: WritableKeyPath<SearchSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings[keyPath: kp] }, set: { v in tool.update { $0[keyPath: kp] = v } })
    }
    func ix<T>(_ kp: WritableKeyPath<IndexSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings.index[keyPath: kp] }, set: { v in tool.updateIndex { $0[keyPath: kp] = v } })
    }
    func note(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !tool.message.isEmpty {
                HStack {
                    Label(tool.message, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("Dismiss")) { tool.message = "" }.buttonStyle(.link)
                }.padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.1)))
            }
            HStack {
                Button(L("Open Search Window")) { tool.showWindow() }
                Button(L("Search Syntax…")) { SearchPanels.syntax(tool) }
            }
            statusCard.anchor("search.index")
            volumesCard.anchor("search.volumes")
            listsCard.anchor("search.lists")
            contentsCard.anchor("search.contents")
            exclusionsCard.anchor("search.exclusions")
            searchingCard.anchor("search.searching")
            resultsCard.anchor("search.results")
            historyCard.anchor("search.history")
            homeCard.anchor("search.home")
            libraryCard.anchor("search.library")
            omissionsCard.anchor("search.omissions")
            journalCard.anchor("search.journal")
            PropertyIndexCard(tool: tool, gatherer: tool.gatherer).anchor("search.properties")
            windowsCard.anchor("search.windows")
            locationCard.anchor("search.location")
        }
    }

    // MARK: Index status

    var statusCard: some View {
        Card(L("Index"), symbol: "externaldrive.badge.checkmark") {
            let st = tool.status
            Text(st.line).font(.callout.bold()).fixedSize(horizontal: false, vertical: true)
            if st.phase == .indexing || st.phase == .catchingUp {
                if let f = st.progress.fraction { ProgressView(value: f) } else { ProgressView().progressViewStyle(.linear) }
                if !st.progress.current.isEmpty { Text(st.progress.current).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
            if st.busyPaused { note(L("Indexing waits while the Mac is busy (high load or little free memory) and carries on by itself.")) }
            if !st.message.isEmpty { note(st.message) }
            if !st.problem.isEmpty { Label(st.problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if !st.unreadable.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label(Lf(L("%d folders couldn't be read"), st.unreadable.count), systemImage: "lock").font(.callout)
                    note(L("macOS protects some folders (Mail, Messages, other apps' data). Full Disk Access lets File Search list them; names only, the files are never opened. A folder macOS refused is not asked for again on its own: press Rescan after granting access."))
                    Button(L("Open Full Disk Access Settings…")) { System.open(.fullDiskAccess) }
                }
            }
            if !st.unwatched.isEmpty { note(Lf(L("Read again on a schedule (no change events): %@"), st.unwatched.joined(separator: ", "))) }
            if !st.offline.isEmpty { note(Lf(L("Offline, kept in the index: %@"), st.offline.joined(separator: ", "))) }
            WrapRow { statusButtons }
            if let saved = st.lastSaved { note(Lf(L("Saved %@. The index is saved daily and when the app quits, with a backup copy."), saved.formatted(date: .abbreviated, time: .shortened))) }
        }
    }

    @ViewBuilder var statusButtons: some View {
        Button(tool.status.updatesPaused ? L("Resume Updates") : L("Pause Updates")) { tool.loadedEngine().setUpdatesPaused(!tool.status.updatesPaused) }
            .help(L("Paused updates are still watched and applied when resumed."))
        if tool.status.phase == .indexing {
            Button(tool.status.indexingPaused ? L("Resume Indexing") : L("Pause Indexing")) { tool.engine?.setIndexingPaused(!tool.status.indexingPaused) }
        }
        Button(L("Rescan")) { tool.loadedEngine().rescan(nil, fast: true) }.help(L("Reads changed folders again, and folders macOS refused before"))
        Button(L("Rebuild…")) {
            if System.ask("search.rebuild", title: L("Build the index again?"), text: L("Searching works with the current index until the new one is ready."), buttons: [L("Rebuild"), L("Cancel")]) == 0 {
                tool.loadedEngine().rebuild(reason: L("Asked in Settings"))
            }
        }
    }

    // MARK: Volumes and folders

    var volumesCard: some View {
        Card(L("Disks and folders"), symbol: "internaldrive") {
            Toggle(L("Add new internal disks automatically"), isOn: ix(\.autoIncludeInternal))
            Toggle(L("Add new external and removable disks automatically"), isOn: ix(\.autoIncludeRemovable))
            Toggle(L("Add network disks automatically"), isOn: ix(\.autoIncludeNetwork))
            Toggle(L("Take unplugged disks out of the index"), isOn: ix(\.dropOffline))
            note(L("Off keeps their names, marked offline, so you can still find what is on them."))
            Picker(L("Read network disks again"), selection: Binding(get: { tool.settings.index.networkSchedule.kind }, set: { v in tool.updateIndex { $0.networkSchedule.kind = v } })) {
                Text(L("Never")).tag(RescanSchedule.Kind.never); Text(L("Every hour")).tag(RescanSchedule.Kind.interval); Text(L("Daily at 3:00")).tag(RescanSchedule.Kind.daily)
            }
            Divider()
            let vols = System.searchVolumes()
            if vols.isEmpty { note(L("No disks found.")) }
            ForEach(vols, id: \.key) { v in
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(isOn: Binding(get: { IndexPlan.includes(v, tool.settings.index) }, set: { on in tool.updateIndex { $0.volumes[v.key, default: VolumeChoice()].include = on } })) {
                        Text("\(v.name)  ").font(.callout) + Text("\(v.path) · \(v.format)\(v.isLocal ? "" : " · " + L("network"))").font(.caption).foregroundStyle(.secondary)
                    }
                    TextField(L("Only these folders (separated by ;)"), text: Binding(get: { tool.settings.index.volumes[v.key]?.includeOnly.joined(separator: ";") ?? "" },
                                                                                     set: { t in tool.updateIndex { $0.volumes[v.key, default: VolumeChoice()].includeOnly = t.split(separator: ";").map { String($0).trimmingCharacters(in: .whitespaces) } } }))
                        .font(.caption).padding(.leading, 20)
                }
            }
            Divider()
            Text(L("Folders")).font(.subheadline.bold())
            note(L("Any folder: a network share, a cloud folder, a disc. Folders inside an indexed disk are already in."))
            ForEach(tool.settings.index.folders) { f in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(f.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(L("Remove")) { tool.updateIndex { $0.folders.removeAll { $0.id == f.id } } }.buttonStyle(.link)
                    }
                    if let k = tool.settings.index.folders.firstIndex(where: { $0.id == f.id }) {
                        Toggle(L("Include subfolders"), isOn: ix(\.folders[k].subfolders)).font(.caption)
                        Toggle(L("Watch for changes"), isOn: ix(\.folders[k].watch)).font(.caption)
                        TextField(L("Show under another path (optional)"), text: ix(\.folders[k].display)).font(.caption)
                        Picker(L("Read again"), selection: ix(\.folders[k].schedule.kind)) {
                            Text(L("Never")).tag(RescanSchedule.Kind.never); Text(L("Every hour")).tag(RescanSchedule.Kind.interval); Text(L("Daily at 3:00")).tag(RescanSchedule.Kind.daily)
                        }.font(.caption)
                    }
                }.padding(.leading, 4)
            }
            Button(L("Add Folder…")) {
                if let u = System.chooseFolder(title: L("Choose a folder to index")) { tool.updateIndex { $0.folders.append(FolderSource(path: u.path)) } }
            }
        }
    }

    var listsCard: some View {
        Card(L("File lists in the index"), symbol: "list.bullet.rectangle") {
            note(L("Add lists of offline discs, backups or removed drives to search them with everything else (EFU, CSV or plain text)."))
            ForEach(tool.settings.index.fileLists) { l in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text((l.path as NSString).lastPathComponent).lineLimit(1)
                        Spacer()
                        Button(L("Remove")) { tool.updateIndex { $0.fileLists.removeAll { $0.id == l.id } } }.buttonStyle(.link)
                    }
                    if let k = tool.settings.index.fileLists.firstIndex(where: { $0.id == l.id }) {
                        TextField(L("Paths starting with"), text: ix(\.fileLists[k].rootFrom)).font(.caption)
                        TextField(L("are now under (the disk mounts elsewhere)"), text: ix(\.fileLists[k].rootTo)).font(.caption)
                    }
                }
            }
            WrapRow { listButtons }
            Toggle(L("Icons, thumbnails and previews for list items"), isOn: s(\.thumbnailsInLists))
            note(L("Off by default: list items often aren't on this Mac, and reading them could wake a disk or download a file."))
        }
    }

    @ViewBuilder var listButtons: some View {
        Button(L("Add File List…")) {
            for u in System.chooseFiles(title: L("Choose file lists"), folders: false) { tool.updateIndex { $0.fileLists.append(FileListSource(path: u.path)) } }
        }
        Button(L("File List Editor…")) { SearchPanels.fileListEditor(tool) }
    }

    // MARK: Contents, exclusions

    var contentsCard: some View {
        Card(L("What the index holds"), symbol: "memorychip") {
            note(L("Names, folders, sizes and dates modified and created are always kept."))
            Toggle(L("Folder sizes (search and sort folders by size)"), isOn: ix(\.folderSizes))
            Toggle(L("Date last opened (more memory)"), isOn: ix(\.dateAccessed))
            Toggle(L("Recent changes (instant “changed in the last 10 minutes”)"), isOn: ix(\.recentChanges))
            Toggle(L("Pause indexing while the Mac is busy"), isOn: ix(\.pauseWhenBusy))
            let per = IndexPlan.bytesPerMillion(tool.settings.index)
            note(Lf(L("Memory: about %@ per million items (an estimate). Now: %@ items, %@."),
                        SizeText.format(Int64(per)), NumberFormatter.localizedString(from: NSNumber(value: tool.status.items), number: .decimal),
                        SizeText.format(Int64(tool.status.memoryBytes))))
            DisclosureGroup(L("Using less memory")) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(MemoryGuidance.tips(tool.settings.index, items: tool.status.items), id: \.self) { Text("• " + $0).font(.caption).fixedSize(horizontal: false, vertical: true) }
                }
            }.font(.callout)
            note(L("Properties (picture sizes, tags, text inside files) are read from each file when a search asks for them, not kept in the index; Spotlight's own index can be asked with spotlight:."))
        }
    }

    var exclusionsCard: some View {
        Card(L("Left out of the index"), symbol: "eye.slash") {
            Toggle(L("Hidden files and folders"), isOn: ix(\.skipHidden))
            Toggle(L("System folders (caches, logs, the system itself)"), isOn: ix(\.skipSystem))
            Toggle(L("Private data (other apps' containers, Mail, Messages, Safari, Photos library…)"), isOn: Binding(get: { !tool.settings.index.otherAppsData }, set: { v in tool.updateIndex { $0.otherAppsData = !v } }))
            note(L("Apps and macOS keep their own data there. Reading it needs Full Disk Access, and macOS blocks it with a “Data Access Blocked” notice otherwise, so it is left out unless you include it here."))
            Toggle(L("Other people's home folders"), isOn: Binding(get: { !tool.settings.index.otherUsersHomes }, set: { v in tool.updateIndex { $0.otherUsersHomes = !v } }))
            note(L("Only your own home folder and Shared are indexed unless you include the other accounts' folders here."))
            Toggle(L("Use the lists below"), isOn: ix(\.exclusionListsOn))
            Text(L("Folders")).font(.subheadline.bold())
            ForEach(tool.settings.index.excludedFolders, id: \.self) { f in
                HStack { Text(f).lineLimit(1).truncationMode(.middle); Spacer(); Button(L("Remove")) { tool.updateIndex { $0.excludedFolders.removeAll { $0 == f } } }.buttonStyle(.link) }
            }
            Button(L("Add Folder…")) { if let u = System.chooseFolder(title: L("Leave this folder out")) { tool.updateIndex { $0.excludedFolders.append(u.path) } } }
            Text(L("Folder names or patterns")).font(.subheadline.bold())
            ForEach(tool.settings.index.excludedPatterns, id: \.self) { p in
                HStack { Text(p).font(.system(.body, design: .monospaced)); Spacer(); Button(L("Remove")) { tool.updateIndex { $0.excludedPatterns.removeAll { $0 == p } } }.buttonStyle(.link) }
            }
            HStack {
                TextField(L("node_modules, *.photoslibrary, regex:…"), text: $newPattern)
                Button(L("Add")) { let p = newPattern.trimmingCharacters(in: .whitespaces); if !p.isEmpty { tool.updateIndex { $0.excludedPatterns.append(p) }; newPattern = "" } }
            }
            TextField(L("Index only files like (*.jpg;*.png, blank = all)"), text: Binding(get: { tool.settings.index.includeOnlyFiles.joined(separator: ";") },
                                                                                         set: { t in tool.updateIndex { $0.includeOnlyFiles = t.split(separator: ";").map(String.init) } }))
            TextField(L("Leave out files like (*.tmp;*.part)"), text: Binding(get: { tool.settings.index.excludeFiles.joined(separator: ";") },
                                                                            set: { t in tool.updateIndex { $0.excludeFiles = t.split(separator: ";").map(String.init) } }))
            note(whatsLeftOut)
            note(L("Changes here re-read the affected places; nothing is rebuilt from scratch."))
        }
    }

    var whatsLeftOut: String {
        let r = tool.settings.index
        var parts: [String] = []
        if r.skipHidden { parts.append(L("hidden items")) }
        if r.skipSystem { parts.append(L("system folders")) }
        if !r.otherAppsData { parts.append(L("private data")) }
        if !r.otherUsersHomes { parts.append(L("other people's home folders")) }
        if r.exclusionListsOn {
            if !r.excludedFolders.isEmpty { parts.append(Lf(L("%d folders"), r.excludedFolders.count)) }
            if !r.excludedPatterns.isEmpty { parts.append(Lf(L("%d folder patterns"), r.excludedPatterns.count)) }
            if !r.includeOnlyFiles.isEmpty { parts.append(L("files not matching the include list")) }
            if !r.excludeFiles.isEmpty { parts.append(L("files matching the leave-out list")) }
        }
        return parts.isEmpty ? L("Nothing is left out.") : Lf(L("Left out now: %@."), parts.joined(separator: ", "))
    }

    // MARK: Searching, results

    var searchingCard: some View {
        Card(L("Searching"), symbol: "magnifyingglass") {
            Text(L("New windows match")).font(.subheadline.bold())
            Toggle(L("Case"), isOn: s(\.match.matchCase))
            Toggle(L("Whole words"), isOn: s(\.match.wholeWord))
            Toggle(L("The whole path (slower)"), isOn: s(\.match.matchPath))
            Toggle(L("Accents exactly (off: e finds é)"), isOn: s(\.match.matchDiacritics))
            Toggle(L("Ignore punctuation"), isOn: s(\.match.ignorePunctuation))
            Toggle(L("Ignore spaces"), isOn: s(\.match.ignoreWhitespace))
            Divider()
            Text(L("Syntax")).font(.subheadline.bold())
            Picker(L("Space and |"), selection: s(\.syntax.andBeforeOr)) {
                Text(L("| first: a b|c = a and (b or c)")).tag(false); Text(L("space first: a b|c = (a and b) or c")).tag(true)
            }
            Toggle(L("Round brackets group too"), isOn: s(\.syntax.roundBrackets))
            Toggle(L("AND, OR and NOT as words"), isOn: s(\.syntax.wordOperators))
            Toggle(L("Wildcards match the whole name"), isOn: s(\.syntax.wildcardsWholeName))
            Toggle(L("A term with / matches the path"), isOn: s(\.syntax.autoPath))
            Toggle(L("1 kB = 1,000 bytes (off: 1,024)"), isOn: s(\.syntax.metricUnits))
            Divider()
            Stepper(Lf(L("Search after a pause of %d ms (0 = at once)"), tool.settings.delay), value: s(\.delay), in: 0...2000, step: 50)
            Toggle(L("Pause only with a large index (a million items or more)"), isOn: s(\.delayOnlyForLargeIndex))
            Stepper(Lf(L("Wait %d ms after typing with an input method"), tool.settings.compositionDelay), value: s(\.compositionDelay), in: 0...2000, step: 50)
            Toggle(L("Show nothing while the box is empty"), isOn: s(\.hideWhenEmpty))
            Toggle(L("Select the search text on click"), isOn: s(\.selectAllOnClick))
            Toggle(L("Put the cursor in the search box when the window comes forward"), isOn: s(\.focusOnActivate))
        }
    }

    var resultsCard: some View {
        Card(L("Results"), symbol: "list.bullet") {
            Picker(L("Sizes"), selection: s(\.sizeStyle)) {
                Text(L("Decimal (kB, as Finder)")).tag(SizeStyle.decimal); Text(L("Binary (KiB)")).tag(SizeStyle.binary); Text(L("JEDEC (KB = 1,024)")).tag(SizeStyle.jedec)
            }
            Picker(L("Size unit"), selection: s(\.sizeUnit)) {
                Text(L("Automatic")).tag(ByteUnit.auto); Text(L("Bytes")).tag(ByteUnit.bytes); Text("KB").tag(ByteUnit.kb); Text("MB").tag(ByteUnit.mb); Text("GB").tag(ByteUnit.gb)
            }
            Toggle(L("Folders first"), isOn: s(\.foldersFirst))
            Toggle(L("Newest first when sorting by a date"), isOn: s(\.newestFirst))
            Toggle(L("Largest first when sorting by size"), isOn: s(\.largestFirst))
            Toggle(L("Keep the last sort for new windows"), isOn: s(\.keepSort))
            Toggle(L("Keep the selection when the search changes"), isOn: s(\.keepSelection))
            Toggle(L("Highlight search words"), isOn: s(\.highlight))
            ColorPicker(L("Highlight colour"), selection: Binding(get: { Color(nsColor: NSColor(hex: tool.settings.highlightColour)) },
                                                                 set: { c in tool.update { $0.highlightColour = NSColor(c).hexString } }))
            Toggle(L("Alternate row colours"), isOn: s(\.alternateRows))
            Toggle(L("Highlight the row under the pointer"), isOn: s(\.hoverHighlight))
            Toggle(L("Lines between groups when showing duplicates by a column"), isOn: s(\.groupDividers))
            ColorPicker(L("Group line colour"), selection: Binding(get: { Color(nsColor: NSColor(hex: tool.settings.dividerColour)) },
                                                                  set: { c in tool.update { $0.dividerColour = NSColor(c).hexString } }))
                .disabled(!tool.settings.groupDividers)
            Toggle(L("Open with a single click (pointer selects)"), isOn: s(\.singleClickOpen))
            Picker(L("Underline names"), selection: s(\.underline)) {
                Text(L("Never")).tag(RowUnderline.never); Text(L("On hover")).tag(RowUnderline.hover); Text(L("Always")).tag(RowUnderline.always)
            }
            Divider()
            Stepper(tool.settings.openManyThreshold == 0 ? L("Never ask before opening many items") : Lf(L("Ask before opening more than %d items"), tool.settings.openManyThreshold),
                    value: s(\.openManyThreshold), in: 0...500)
            Toggle(L("Copied paths in quotes"), isOn: s(\.quotePaths))
            Toggle(L("Renaming selects the name without the extension"), isOn: s(\.renameSelectsStem))
            Toggle(L("Ask before deleting immediately"), isOn: s(\.confirmPermanentDelete))
            note(L("Move to Trash (⌘⌫) is the default and can be undone; Delete Immediately (⌥⌘⌫) can't."))
            Toggle(L("Close the window after opening an item"), isOn: s(\.closeAfterOpen))
        }
    }

    var historyCard: some View {
        Card(L("History"), symbol: "clock.arrow.circlepath") {
            Toggle(L("Keep a search history"), isOn: s(\.historyOn))
            note(L("Searches are kept when you press Return or act on a result, and show in the search box's menu."))
            Stepper(Lf(L("Keep searches for %d days"), tool.settings.historyDays), value: s(\.historyDays), in: 1...3650).disabled(!tool.settings.historyOn)
            Button(L("Clear Search History")) { tool.clearHistory() }.disabled(tool.history.entries.isEmpty)
            Divider()
            Toggle(L("Count how often items are opened"), isOn: s(\.runHistoryOn))
            note(L("Return in the search box picks the item opened most; run count is also a column and a sort."))
            Stepper(tool.settings.runHistoryDays == 0 ? L("Keep run counts forever") : Lf(L("Keep run counts for %d days"), tool.settings.runHistoryDays),
                    value: s(\.runHistoryDays), in: 0...3650)
            Button(L("Clear Run Counts")) { tool.clearRunHistory() }.disabled(tool.runHistory.records.isEmpty)
        }
    }

    var homeCard: some View {
        Card(L("New windows start with"), symbol: "house") {
            Toggle(L("An empty search (off: the last search)"), isOn: Binding(get: { tool.settings.home.text != nil }, set: { on in tool.update { $0.home.text = on ? "" : nil } }))
            Picker(L("Filter"), selection: Binding(get: { tool.settings.home.filter ?? "__last" }, set: { v in tool.update { $0.home.filter = v == "__last" ? nil : v } })) {
                Text(L("The last one used")).tag("__last")
                ForEach(tool.library.filters.filter { !$0.separator }) { Text($0.name).tag($0.id) }
            }
            Picker(L("View"), selection: Binding(get: { tool.settings.home.view?.rawValue ?? "__last" }, set: { v in tool.update { $0.home.view = ResultsView(rawValue: v) } })) {
                Text(L("The last one used")).tag("__last")
                ForEach(ResultsView.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            }
            Toggle(L("Open new searches as tabs"), isOn: s(\.newSearchesInTabs))
            Toggle(L("Reopen the last session's searches"), isOn: s(\.restoreSession))
        }
    }

    var libraryCard: some View {
        Card(L("Filters, bookmarks and macros"), symbol: "line.3.horizontal.decrease.circle") {
            note(Lf(L("%d filters, %d bookmarks, %d macros. They are kept in their own file; if it changes outside the app you are asked whether to reload it."),
                        tool.library.filters.filter { !$0.separator }.count, tool.library.bookmarks.count, tool.library.macros.count))
            WrapRow { libraryButtons }
            Toggle(L("Filters in the sidebar"), isOn: s(\.filterSidebar))
            Toggle(L("Folders in the sidebar"), isOn: s(\.folderSidebar))
        }
    }

    @ViewBuilder var libraryButtons: some View {
        Button(L("Organize…")) { SearchPanels.organizeFilters(tool) }
        Button(L("Show File in Finder")) { System.reveal(tool.libraryURL) }
        Button(L("Restore Built-in Filters")) { var l = tool.library; l.filters = SearchLibrary.builtInFilters + l.filters.filter { f in !SearchLibrary.builtInFilters.contains { $0.id == f.id } }; tool.saveLibrary(l) }
    }

    var omissionsCard: some View {
        Card(L("Hidden results"), symbol: "eye.slash.circle") {
            Toggle(L("Hide chosen results from every search"), isOn: s(\.omissionsOn))
            note(Lf(L("%d items and %d patterns hidden; %d until quit."), tool.omissions.paths.count, tool.omissions.patterns.count, tool.temporaryOmissions.count))
            Button(L("Organize Hidden Results…")) { SearchPanels.omissions(tool) }
        }
    }

    var journalCard: some View {
        Card(L("Change journal"), symbol: "list.bullet.clipboard") {
            Toggle(L("Keep a journal of changes while the app runs"), isOn: s(\.journalOn))
            Stepper(Lf(L("Keep the newest %d changes"), tool.settings.journalMax), value: s(\.journalMax), in: 100...100_000, step: 500)
            Button(L("Open Journal…")) { SearchPanels.journal(tool) }
            note(L("The journal can put back renames and moves, including ones made by other apps, and shows statistics."))
        }
    }

    var windowsCard: some View {
        Card(L("Search windows"), symbol: "macwindow") {
            TextField(L("Window title"), text: s(\.windowTitleFormat))
            note(L("%search%, %count%, %filter% and %app% are replaced."))
            TextField(L("Status bar for one selected item"), text: s(\.statusFormat))
            note(L("%size%, %modified%, %name%, %path% and %type% are replaced."))
            HStack {
                Text(tool.settings.externalFileManager.isEmpty ? L("Folders open in Finder") : Lf(L("Folders open in %@"), (tool.settings.externalFileManager as NSString).lastPathComponent))
                Spacer()
                Button(L("Choose App…")) { if let u = System.chooseFiles(title: L("Choose a file manager"), types: [.application], folders: false).first { tool.update { $0.externalFileManager = u.path } } }
                if !tool.settings.externalFileManager.isEmpty { Button(L("Use Finder")) { tool.update { $0.externalFileManager = "" } }.buttonStyle(.link) }
            }
            Toggle(L("Keep the index in memory between searches"), isOn: s(\.keepIndexLoaded))
            note(tool.settings.keepIndexLoaded
                 ? L("The index is loaded when the app starts and followed live, so every search is instant. It uses memory all the time (see What the index holds).")
                 : Lf(L("The index is loaded when a search window opens and saved and released %d minutes after the last one closes. Changes made in between are caught up from macOS's change history when it is loaded again. A Mac that never searches never reads its disk for the index."), tool.settings.releaseMinutes))
            Stepper(Lf(L("Results text size %d %%"), tool.settings.textScale), value: s(\.textScale), in: 75...200, step: 5)
        }
    }

    var locationCard: some View {
        Card(L("Where the index is kept"), symbol: "folder") {
            Text(tool.indexURL.path).font(.caption).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
            WrapRow { locationButtons }
            Toggle(L("A file per Mac and user (an index folder shared between Macs)"), isOn: ix(\.perComputerName))
            Toggle(L("Save the index every day"), isOn: ix(\.dailySave))
            note(L("The index is never part of a settings backup: it is rebuilt from the disks."))
        }
    }

    @ViewBuilder var locationButtons: some View {
        Button(L("Change…")) { if let u = System.chooseFolder(title: L("Keep the index in")) { tool.updateIndex { $0.indexFolder = u.path } } }
        if !tool.settings.index.indexFolder.isEmpty { Button(L("Use the Default")) { tool.updateIndex { $0.indexFolder = "" } } }
        Button(L("Show in Finder")) { System.reveal(tool.indexURL) }
    }
}

/// Buttons side by side, wrapping onto the next line when the row is too narrow.
struct WrapRow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let w = rows.map { $0.width }.max() ?? 0
        let h = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width.map { min($0, w) } ?? w, height: h)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let sz = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - sz.height) / 2), proposal: ProposedViewSize(sz))
                x += sz.width + spacing
            }
            y += row.height + spacing
        }
    }
    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }
    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [], cur = Row()
        for i in subviews.indices {
            let sz = subviews[i].sizeThatFits(.unspecified)
            let needed = cur.items.isEmpty ? sz.width : cur.width + spacing + sz.width
            if !cur.items.isEmpty && needed > width { rows.append(cur); cur = Row() }
            cur.width = cur.items.isEmpty ? sz.width : cur.width + spacing + sz.width
            cur.height = max(cur.height, sz.height)
            cur.items.append(i)
        }
        if !cur.items.isEmpty { rows.append(cur) }
        return rows
    }
}
