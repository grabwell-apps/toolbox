import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// File Tools' page below the tool's switch. Settings apply at once (no Save, no Cancel).
struct FileToolsSettingsPage: View {
    @ObservedObject var tool: FileToolsTool
    @ObservedObject var model: AppModel
    @State private var selectedPreset: String?
    @State private var editing: ImagePreset?
    @State private var variablesHelp = false

    func off(_ part: String) -> Bool { !tool.partOn(part) }
    func img<T>(_ kp: WritableKeyPath<ImageSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings.images[keyPath: kp] }, set: { v in tool.updateImages { $0[keyPath: kp] = v } })
    }
    func ren<T>(_ kp: WritableKeyPath<RenameSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings.rename[keyPath: kp] }, set: { v in tool.updateRename { $0[keyPath: kp] = v } })
    }
    func tpl<T>(_ kp: WritableKeyPath<TemplateSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings.templates[keyPath: kp] }, set: { v in tool.updateTemplates { $0[keyPath: kp] = v } })
    }
    func sum<T>(_ kp: WritableKeyPath<ChecksumSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings.checksums[keyPath: kp] }, set: { v in tool.updateChecksums { $0[keyPath: kp] = v } })
    }
    func note(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !tool.status.isEmpty {
                HStack {
                    Label(tool.status, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("Dismiss")) { tool.status = "" }.buttonStyle(.link)
                }.padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.1)))
            }
            finderCard.anchor("filetools.finder")
            renameCard.anchor("filetools.rename").greyed(off("rename"))
            presetsCard.anchor("filetools.presets").greyed(off("images"))
            encodingCard.anchor("filetools.encoding").greyed(off("images"))
            outputCard.anchor("filetools.output").greyed(off("images"))
            transformsCard.anchor("filetools.transforms").greyed(off("images"))
            jobsCard.anchor("filetools.jobs").greyed(off("images"))
            automationCard.anchor("filetools.dropzones").greyed(off("automation"))
            templatesCard.anchor("filetools.templates").greyed(off("templates"))
            checksumsCard.anchor("filetools.checksums").greyed(off("checksums"))
            linksCard
        }
        .onAppear { tool.refreshExtensionStatus() }
        .sheet(item: $editing) { p in ImagePresetEditor(tool: tool, preset: p) { editing = nil } }
    }

    // MARK: Finder

    var finderCard: some View {
        Card(L("Finder right-click menu"), symbol: "contextualmenu.and.cursorarrow") {
            HStack(alignment: .top) {
                Image(systemName: tool.extensionStatus == .on ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(tool.extensionStatus == .on ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Finder extension")).font(.callout.bold())
                    Text(tool.extensionStatus.title).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            HStack {
                if tool.extensionStatus == .off {
                    Button(L("Switch On")) { if !System.enableFinderExtension() { System.showFinderExtensionSettings() }; tool.refreshExtensionStatus() }
                }
                Button(L("Open Extension Settings…")) { System.showFinderExtensionSettings() }
                Button(L("Check Again")) { tool.refreshExtensionStatus() }.buttonStyle(.link)
            }
            note(L("If you dismissed macOS's warning the first time the app opened, it never ran from Applications and nothing registered: open it once from Applications. Without the extension, the same commands are under right-click › Services (or Quick Actions)."))
            Divider()
            ForEach(FinderSettings.order, id: \.self) { id in
                Picker(FileToolsSettingsPage.commandTitle(id), selection: Binding(get: { tool.settings.finder.placement(id) },
                                                                                   set: { v in tool.updateFinder { $0.placements[id] = v } })) {
                    ForEach(FinderPlacement.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            Toggle(L("Hide icons in the menu"), isOn: Binding(get: { tool.settings.finder.hideIcons }, set: { v in tool.updateFinder { $0.hideIcons = v } }))
            note(L("A command shows only when it fits what you right-clicked (picture commands for pictures, New File Here on a folder's background or one selected folder). Each appears once."))
        }
    }

    static func commandTitle(_ id: String) -> String {
        switch id {
        case "rename": return L("Rename…")
        case "images": return L("Resize and Convert")
        case "checksums": return L("Checksums…")
        case "newfile": return L("New File Here")
        case "searchhere": return L("Search Here…")
        case "diskmap": return L("Show Disk Space")
        case "dupes": return L("Find Duplicates")
        case "uninstall": return L("Uninstall with Leftovers…")
        case "whosusing": return L("What's Using This?")
        default: return L("Copy Path")
        }
    }

    // MARK: Rename

    var renameCard: some View {
        Card(L("Batch rename"), symbol: "pencil.and.list.clipboard") {
            HStack {
                Button(L("Open Batch Rename…")) { tool.openRename([]) }
                Button(L("Undo Last Rename")) { tool.undoLastRename() }.disabled(tool.history.lastUndoable == nil)
                Button(L("Rename Log")) { System.open(tool.logURL) }.buttonStyle(.link).disabled(!FileManager.default.fileExists(atPath: tool.logURL.path))
            }
            Toggle(L("Suggest recent text in Search and Replace"), isOn: ren(\.autoComplete))
            Stepper(Lf(L("Recent items to keep: %d"), tool.settings.rename.maxRecent), value: ren(\.maxRecent), in: 0...20)
                .disabled(!tool.settings.rename.autoComplete).padding(.leading, 18)
            Toggle(L("Remember the last text and options"), isOn: ren(\.remember))
            note(L("Options are saved as you change them, so closing the window keeps them."))
            if !tool.settings.rename.presets.isEmpty {
                Text(L("Presets")).font(.subheadline.bold())
                ForEach(tool.settings.rename.presets) { p in
                    HStack {
                        Text(p.name)
                        Spacer()
                        Button { tool.updateRename { $0.presets.removeAll { $0.id == p.id } } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel(Lf(L("Delete %@"), p.name))
                    }.font(.callout)
                }
            }
        }
    }

    // MARK: Picture presets

    var presetsCard: some View {
        Card(L("Picture presets"), symbol: "photo.stack") {
            note(L("Sizes for the resize window and presets for Finder's Resize and Convert menu, in folders shown as submenus."))
            let presets = tool.settings.images.presets
            ForEach(Array(presets.enumerated()), id: \.element.id) { i, p in
                HStack(spacing: 8) {
                    Toggle("", isOn: Binding(get: { p.enabled }, set: { v in tool.updateImages { s in if let j = s.presets.firstIndex(where: { $0.id == p.id }) { s.presets[j].enabled = v } } }))
                        .labelsHidden().toggleStyle(.checkbox).accessibilityLabel(Lf(L("Use %@"), p.name))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.path).font(.callout)
                        Text(p.summary).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { move(p.id, -1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless).disabled(i == 0).accessibilityLabel(L("Move up"))
                    Button { move(p.id, 1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless).disabled(i == presets.count - 1).accessibilityLabel(L("Move down"))
                    Menu {
                        Button(L("Edit…")) { editing = p }
                        Button(L("Duplicate")) { duplicate(p) }
                        Button(L("Export…")) { export(ImagePresetFile.selection(presets, preset: p.id, folder: nil)) }
                        if !p.folder.isEmpty { Button(Lf(L("Export the Folder “%@”…"), p.folder.joined(separator: " ▸ "))) { export(ImagePresetFile.selection(presets, preset: nil, folder: p.folder)) } }
                        Divider()
                        Button(L("Delete…")) { delete(p) }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                        .accessibilityLabel(Lf(L("Actions for %@"), p.name))
                }
                .padding(.vertical, 2)
                .background(selectedPreset == p.id ? Color.accentColor.opacity(0.1) : .clear)
                .contentShape(Rectangle())
                .onTapGesture { selectedPreset = p.id }
                .onTapGesture(count: 2) { editing = p }
            }
            HStack {
                Button(L("Add Preset")) {
                    let (list, p) = ImagePresetFile.addNew(to: tool.settings.images.presets, after: selectedPreset)
                    tool.updateImages { $0.presets = list }
                    selectedPreset = p.id
                    editing = p
                }
                Button(L("Import…")) { importPresets() }
                Button(L("Export All…")) { export(presets) }
                Spacer()
                Button(L("Restore Built-in Presets")) {
                    tool.updateImages { s in
                        for d in ImagePreset.defaults(canWrite: ImageCodecs.canWrite) where !s.presets.contains(where: { $0.id == d.id }) { s.presets.append(d) }
                    }
                }.buttonStyle(.link)
            }
        }
    }

    func move(_ id: String, _ by: Int) {
        tool.updateImages { s in
            guard let i = s.presets.firstIndex(where: { $0.id == id }) else { return }
            let j = i + by
            guard j >= 0, j < s.presets.count else { return }
            s.presets.swapAt(i, j)
        }
    }

    func duplicate(_ p: ImagePreset) {
        var c = p
        c.id = UUID().uuidString
        c.builtIn = false
        c.name = UniqueName.next(p.name, taken: Set(tool.settings.images.presets.filter { $0.folder == p.folder }.map(\.name)))
        tool.updateImages { s in
            if let i = s.presets.firstIndex(where: { $0.id == p.id }) { s.presets.insert(c, at: i + 1) } else { s.presets.append(c) }
        }
        selectedPreset = c.id
    }

    func delete(_ p: ImagePreset) {
        let r = System.ask("delete-preset", title: Lf(L("Delete %@?"), p.name),
                           text: p.builtIn ? L("Built-in presets come back with Restore Built-in Presets.") : L("This can't be undone, but you can export presets first."),
                           buttons: [L("Delete"), L("Cancel")])
        guard r == 0 else { return }
        tool.updateImages { s in
            s.presets.removeAll { $0.id == p.id }
            if s.lastPreset == p.id { s.lastPreset = "custom" }
            for i in s.tiles.indices { s.tiles[i].presets.removeAll { $0 == p.id } }
        }
    }

    func export(_ list: [ImagePreset]) {
        guard !list.isEmpty, let url = System.chooseSaveURL(name: L("Picture presets.json"), type: .json) else { return }
        do { try System.write(ImagePresetFile.encode(list), to: url); tool.status = Lf(L("Exported %d presets."), list.count) }
        catch { tool.status = error.localizedDescription }
    }

    func importPresets() {
        guard let url = System.chooseFiles(title: L("Choose a picture presets file"), types: [.json], folders: false).first else { return }
        do {
            let incoming = try ImagePresetFile.decode(Data(contentsOf: url))
            let (list, first) = ImagePresetFile.merge(incoming, into: tool.settings.images.presets)
            tool.updateImages { $0.presets = list }
            selectedPreset = first
            tool.status = Lf(L("Imported %d presets."), incoming.count)
        } catch { tool.status = error.localizedDescription }
    }

    // MARK: Encoding

    var encodingCard: some View {
        Card(L("Encoding"), symbol: "slider.horizontal.3") {
            Picker(L("When the original's format can't be written, use"), selection: img(\.fallbackFormat)) {
                ForEach(ImageCodecs.outputFormats.filter { ![.same, .pdf, .dataURI].contains($0) }, id: \.self) { Text($0.title).tag($0) }
            }
            ForEach(ImageCodecs.outputFormats.filter(\.isLossy), id: \.self) { f in
                LabeledSlider(title: Lf(L("%@ quality"), f.title),
                              value: Binding(get: { Double(tool.settings.images.qualities[f.rawValue] ?? f.defaultQuality) },
                                             set: { v in tool.updateImages { $0.qualities[f.rawValue] = Int(v) } }), range: 1...100, step: 1)
            }
            note(L("Recommended: 80–92. PNG has no quality setting: it never loses detail."))
            Picker(L("PNG interlacing"), selection: img(\.pngInterlace)) { ForEach(PNGInterlace.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("TIFF compression"), selection: img(\.tiffCompression)) { ForEach(ImageCodecs.tiffCompressions, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("JPEG extension"), selection: img(\.jpegExtension)) { Text(".jpg").tag("jpg"); Text(".jpeg").tag("jpeg") }
            Picker(L("HEIC extension"), selection: img(\.heicExtension)) { Text(".heic").tag("heic"); Text(".heif").tag("heif") }
            Picker(L("Bits per channel"), selection: img(\.bitDepth)) { ForEach(BitDepth.allCases, id: \.self) { Text($0.title).tag($0) } }
            note(L("16 bits keep more detail in high-range pictures. HDR photos stay HDR unless 8 bits are forced."))
            Picker(L("Colours"), selection: img(\.colorHandling)) { ForEach(ColorHandling.allCases, id: \.self) { Text($0.title).tag($0) } }
            note(Lf(L("This Mac writes: %@."), ImageCodecs.outputFormats.filter { ![.same].contains($0) }.map(\.title).joined(separator: ", ")))
        }
    }

    // MARK: Results

    var outputCard: some View {
        Card(L("Results"), symbol: "folder") {
            ImageOptionsForm(tool: tool)
            Toggle(L("Add the preset's name to file names"), isOn: img(\.addPresetName))
            Toggle(L("Keep the folder structure when a folder is added"), isOn: img(\.keepSubfolders))
            Toggle(L("Include the added folder itself"), isOn: img(\.includeTopFolder)).disabled(!tool.settings.images.keepSubfolders).padding(.leading, 18)
            Picker(L("After a successful conversion, the original"), selection: img(\.afterSuccess)) {
                ForEach(OriginalHandling.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if tool.settings.images.afterSuccess == .moveToFolder { FolderRow(path: img(\.afterSuccessFolder), title: L("Folder for originals")) }
            if tool.settings.images.afterSuccess == .delete {
                HStack {
                    Label(L("Originals are deleted for good, without going to the Trash."), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout)
                    Button(L("Change Back")) { tool.updateImages { $0.afterSuccess = .trash } }
                }
            }
            HStack {
                ColorPicker(L("Background where transparency can't be kept (JPEG)"), selection: hexColor(\.background), supportsOpacity: false)
            }
            HStack {
                ColorPicker(L("Bars colour for Fit with bars"), selection: hexColor(\.letterboxColor), supportsOpacity: false)
            }
            Group {
                Text(L("Write into results")).font(.subheadline.bold())
                TextField(L("Title"), text: img(\.metadataEdit.title)).textFieldStyle(.roundedBorder)
                TextField(L("Author"), text: img(\.metadataEdit.author)).textFieldStyle(.roundedBorder)
                TextField(L("Copyright"), text: img(\.metadataEdit.copyright)).textFieldStyle(.roundedBorder)
                TextField(L("Description"), text: img(\.metadataEdit.description)).textFieldStyle(.roundedBorder)
                TextField(L("Keywords, separated by commas"), text: img(\.metadataEdit.keywords)).textFieldStyle(.roundedBorder)
                let extra = tool.settings.images.metadataEdit.tags.sorted { $0.key < $1.key }
                if !extra.isEmpty {
                    Text(L("More tags (from Edit Metadata)")).font(.callout)
                    ForEach(extra, id: \.key) { k, v in
                        HStack {
                            Text(MetadataTag.tag(k)?.title ?? k).frame(width: 140, alignment: .leading)
                            Text(v.isEmpty ? L("removed from results") : v).foregroundStyle(v.isEmpty ? .secondary : .primary).lineLimit(1).truncationMode(.tail)
                            Spacer()
                            Button { tool.updateImages { $0.metadataEdit.tags.removeValue(forKey: k) } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).accessibilityLabel(Lf(L("Remove %@"), MetadataTag.tag(k)?.title ?? k))
                        }.font(.callout)
                    }
                }
                Button(L("Edit a Picture's Metadata…")) { tool.openMetadata() }
                note(L("Not every format holds every detail (PNG and GIF keep few)."))
            }
        }
    }

    func hexColor(_ kp: WritableKeyPath<ImageSettings, String>) -> Binding<Color> {
        Binding(get: { Color(nsColor: NSColor(hex: tool.settings.images[keyPath: kp])) },
                set: { c in tool.updateImages { $0[keyPath: kp] = (NSColor(c).usingColorSpace(.sRGB) ?? .white).hexString } })
    }

    // MARK: Transforms

    var transformsCard: some View {
        Card(L("Changes to every picture"), symbol: "wand.and.rays") {
            note(L("These apply to every job until you turn them off."))
            HStack {
                Text(L("Crop (pixels: left, top, width, height)")).font(.callout)
                Spacer()
                Button(L("Crop…")) { tool.openCrop() }.help(L("Draw the crop on a picture, with rulers, zoom and aspect ratios"))
            }
            HStack {
                NumberBox(title: "X", value: img(\.crop.x)); NumberBox(title: "Y", value: img(\.crop.y))
                NumberBox(title: L("W"), value: img(\.crop.width)); NumberBox(title: L("H"), value: img(\.crop.height))
                if !tool.settings.images.crop.isEmpty { Button(L("No Crop")) { tool.updateImages { $0.crop = CropRect() } } }
            }
            note(L("Width or height 0 = no crop. The crop is taken from the upright picture before resizing."))
            Toggle(L("Remove the background (keeps the subject)"), isOn: img(\.removeBackground))
            Toggle(L("Replace a colour"), isOn: Binding(get: { tool.settings.images.colorSwap != nil },
                                                      set: { v in tool.updateImages { $0.colorSwap = v ? ColorSwap() : nil } }))
            if tool.settings.images.colorSwap != nil {
                VStack(alignment: .leading) {
                    AlphaColorRow(title: L("Colour to replace (the colour panel's magnifier picks from the screen)"), hex: Binding(get: { tool.settings.images.colorSwap?.from ?? "#FFFFFFFF" }, set: { v in tool.updateImages { $0.colorSwap?.from = v } }))
                    AlphaColorRow(title: L("New colour (opacity 0 = transparent)"), hex: Binding(get: { tool.settings.images.colorSwap?.to ?? "#FFFFFF00" }, set: { v in tool.updateImages { $0.colorSwap?.to = v } }))
                    LabeledSlider(title: L("Tolerance"), value: Binding(get: { tool.settings.images.colorSwap?.tolerance ?? 10 }, set: { v in tool.updateImages { $0.colorSwap?.tolerance = v } }), range: 0...100)
                }.padding(.leading, 18)
            }
            HStack {
                Text(L("Look and filters")).font(.subheadline.bold())
                Spacer()
                Button(L("Adjust with Preview…")) { tool.openAdjust() }
            }
            Picker(L("Look"), selection: img(\.look)) { ForEach(ImageLook.allCases, id: \.self) { Text($0.title).tag($0) } }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), alignment: .topLeading)], alignment: .leading) {
                ForEach(FilterKind.allCases, id: \.self) { k in FilterRow(tool: tool, kind: k) }
            }
            Divider()
            Stepper(tool.settings.images.targetKB == 0 ? L("Target file size: off") : Lf(L("Target file size: %d KB"), tool.settings.images.targetKB),
                    value: img(\.targetKB), in: 0...100_000, step: 50)
            if tool.settings.images.targetKB > 0 {
                Picker(L("To reach it"), selection: img(\.targetStrategy)) { ForEach(TargetStrategy.allCases, id: \.self) { Text($0.title).tag($0) } }
                note(L("Metadata counts toward the size."))
            }
            Stepper(tool.settings.images.maxLongSide == 0 ? L("Longest side at most: no limit") : Lf(L("Longest side at most: %d px"), tool.settings.images.maxLongSide),
                    value: img(\.maxLongSide), in: 0...20_000, step: 100)
            Toggle(L("Square power-of-two size (textures)"), isOn: img(\.powerOfTwo))
            Divider()
            Text(L("PDF and GIF")).font(.subheadline.bold())
            Toggle(L("Put all pictures into one PDF (format PDF)"), isOn: img(\.stitchPDF))
            TextField(L("Name of the PDF or GIF (blank: the first file's)"), text: img(\.pdfName)).textFieldStyle(.roundedBorder)
            SecureField(L("PDF password (optional)"), text: img(\.pdfPassword)).textFieldStyle(.roundedBorder)
            TextField(L("PDF pages to turn into pictures, e.g. 1-3, 5 (blank: all)"), text: img(\.pdfPages)).textFieldStyle(.roundedBorder)
            LabeledSlider(title: L("PDF page magnification"), value: img(\.pdfScale), range: 0.5...6, step: 0.5, format: "%.1f×")
            Toggle(L("Make one animated GIF from several pictures (format GIF)"), isOn: img(\.gifFromImages))
            if tool.settings.images.gifFromImages {
                LabeledSlider(title: L("Frames per second"), value: img(\.gifFPS), range: 1...30)
                Stepper(tool.settings.images.gifLoops == 0 ? L("Repeats forever") : Lf(L("Plays %d times"), tool.settings.images.gifLoops), value: img(\.gifLoops), in: 0...100)
            }
        }
    }

    // MARK: Jobs

    var jobsCard: some View {
        Card(L("Conversion jobs"), symbol: "gearshape.2") {
            Stepper(tool.settings.images.parallel == 0 ? Lf(L("Files at once: automatic (%d)"), tool.settings.images.jobs(cores: ProcessInfo.processInfo.activeProcessorCount))
                    : Lf(L("Files at once: %d"), tool.settings.images.parallel), value: img(\.parallel), in: 0...16)
            Toggle(L("Low-power mode (one file at a time, low priority)"), isOn: img(\.lowPower))
            Text(L("When everything is done")).font(.subheadline.bold())
            Toggle(L("Play a sound"), isOn: img(\.playSound))
            Toggle(L("Bounce the Dock icon"), isOn: img(\.bounceDock))
            Toggle(L("Copy the results to the clipboard as files"), isOn: img(\.copyResults))
            Toggle(L("Remove finished files from the list"), isOn: img(\.removeFinished))
            Toggle(L("Put the Mac to sleep"), isOn: img(\.sleepWhenDone))
            Toggle(L("Quit the app"), isOn: img(\.quitWhenDone))
            if tool.settings.images.quitWhenDone {
                LabeledSlider(title: L("After (seconds)"), value: img(\.quitDelay), range: 0...10, step: 0.1, format: "%.1f").padding(.leading, 18)
                note(L("Never quits when a file failed."))
            }
            Toggle(L("Start at once for files sent from Finder, drop zones and links"), isOn: img(\.startAutomatically))
            note(L("The app isn't sandboxed, so it can write wherever you can; no folder access needs granting."))
        }
    }

    // MARK: Drop zones and watched folders

    var automationCard: some View {
        Card(L("Drop zones and watched folders"), symbol: "square.grid.2x2") {
            ForEach(tool.settings.images.tiles) { t in tileRow(t) }
            HStack {
                Button(L("Add Drop Zone")) {
                    var n = 1
                    while tool.settings.images.tiles.contains(where: { $0.name == Lf(L("Drop zone %d"), n) }) { n += 1 }
                    let first = tool.settings.images.presets.first?.id
                    tool.updateImages { $0.tiles.append(DropTile(name: Lf(L("Drop zone %d"), n), presets: first.map { [$0] } ?? [])) }
                }
                Picker(L("Tiles in a"), selection: img(\.tilesLayout)) { ForEach(TileLayout.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
                Spacer()
                Button(L("Show Drop Zones")) { tool.openDropZones() }.disabled(tool.settings.images.tiles.isEmpty)
            }
            Divider()
            Text(L("Watched folders")).font(.subheadline.bold())
            note(L("Pictures arriving in a watched folder are converted with its preset into a “Converted” folder inside it."))
            ForEach(tool.settings.images.watches) { w in
                HStack {
                    Toggle("", isOn: Binding(get: { w.enabled }, set: { v in tool.updateImages { s in if let i = s.watches.firstIndex(where: { $0.id == w.id }) { s.watches[i].enabled = v } } }))
                        .labelsHidden().toggleStyle(.checkbox)
                    Text((w.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Picker(L("Preset"), selection: Binding(get: { w.preset }, set: { v in tool.updateImages { s in if let i = s.watches.firstIndex(where: { $0.id == w.id }) { s.watches[i].preset = v } } })) {
                        ForEach(tool.settings.images.presets) { p in Text(p.path).tag(p.id) }
                    }.labelsHidden().frame(maxWidth: 200)
                    Button { tool.updateImages { $0.watches.removeAll { $0.id == w.id } } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                        .accessibilityLabel(L("Stop watching"))
                }.font(.callout)
            }
            Button(L("Watch a Folder…")) {
                if let u = System.chooseFolder(title: L("Choose a folder to watch")), let p = tool.settings.images.presets.first {
                    tool.updateImages { $0.watches.append(WatchFolder(path: u.path, preset: p.id)) }
                }
            }
        }
    }

    func tileRow(_ t: DropTile) -> some View {
        let problems = DropTile.problems(t, among: tool.settings.images.tiles)
        func set(_ f: @escaping (inout DropTile) -> Void) { tool.updateImages { s in if let i = s.tiles.firstIndex(where: { $0.id == t.id }) { f(&s.tiles[i]) } } }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                ColorPicker("", selection: Binding(get: { Color(nsColor: NSColor(hex: t.color)) }, set: { c in set { $0.color = (NSColor(c).usingColorSpace(.sRGB) ?? .blue).hexString } }), supportsOpacity: false).labelsHidden()
                TextField(L("Name"), text: Binding(get: { t.name }, set: { v in set { $0.name = v } })).textFieldStyle(.roundedBorder)
                Menu(t.presets.isEmpty ? L("Choose presets") : Lf(L("%d presets"), t.presets.count)) {
                    ForEach(tool.settings.images.presets) { p in
                        Toggle(p.path, isOn: Binding(get: { t.presets.contains(p.id) }, set: { v in set { tile in if v { tile.presets.append(p.id) } else { tile.presets.removeAll { $0 == p.id } } } }))
                    }
                }.fixedSize()
                Button { tool.updateImages { $0.tiles.removeAll { $0.id == t.id } } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    .accessibilityLabel(Lf(L("Delete %@"), t.name))
            }
            ForEach(problems, id: \.self) { Text($0).font(.caption).foregroundStyle(.red) }
        }
    }

    // MARK: Templates

    var templatesCard: some View {
        Card(L("New file from templates"), symbol: "doc.badge.plus") {
            HStack {
                Image(systemName: "folder")
                Text((tool.templatesFolder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(L("Open")) { tool.openTemplatesFolder() }
                Button(L("Change…")) {
                    if let u = System.chooseFolder(title: L("Choose the templates folder (e.g. in iCloud Drive to share it between Macs)")) { tool.updateTemplates { $0.folder = u.path } }
                }
                if !tool.settings.templates.folder.isEmpty { Button(L("Default")) { tool.updateTemplates { $0.folder = "" } }.buttonStyle(.link) }
            }.font(.callout)
            let list = tool.templates()
            if list.isEmpty { note(L("No templates yet: put files or folders in the templates folder.")) }
            else { note(Lf(L("In the menu: %@"), list.map(\.title).joined(separator: ", "))) }
            Toggle(L("Hide file extensions in the menu"), isOn: tpl(\.hideExtension))
            Toggle(L("Hide leading numbers (“1. Notes” shows as “Notes”)"), isOn: tpl(\.hideLeadingDigits))
            note(L("Numbers then only set the order; the new item loses them too."))
            HStack {
                Toggle(L("Replace variables in names ($YYYY, $MM, $DD, $PARENT, $USER…)"), isOn: tpl(\.replaceVariables))
                Button { variablesHelp.toggle() } label: { Image(systemName: "questionmark.circle") }.buttonStyle(.borderless).accessibilityLabel(L("Variables"))
                    .popover(isPresented: $variablesHelp) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Templates.variables, id: \.token) { v in HStack { Text(v.token).font(.system(.callout, design: .monospaced)); Text(v.meaning).font(.callout) } }
                        }.padding(12)
                    }
            }
            Toggle(L("Ask for the name first"), isOn: tpl(\.askName))
        }
    }

    // MARK: Checksums

    var checksumsCard: some View {
        Card(L("Checksums"), symbol: "number") {
            Text(L("Algorithms")).font(.subheadline.bold())
            let families = HashAlgorithm.allCases.reduce(into: [String]()) { if !$0.contains($1.family) { $0.append($1.family) } }
            ForEach(families, id: \.self) { fam in
                Text(fam).font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)], alignment: .leading) {
                    ForEach(HashAlgorithm.allCases.filter { $0.family == fam }, id: \.self) { a in
                        Toggle(a.title, isOn: Binding(get: { tool.settings.checksums.algorithms.contains(a) },
                                                      set: { v in tool.updateChecksums { s in if v { s.algorithms.append(a); s.algorithms.sort() } else { s.algorithms.removeAll { $0 == a } } } }))
                    }
                }
            }
            note(L("Quick checks and older hashes only show accidental damage: matches with them are marked as weak."))
            HStack {
                Button(L("Open Checksum Files with This App")) {
                    let n = System.makeDefaultApp(forExtensions: ChecksumFile.extensions)
                    tool.status = n > 0 ? Lf(L("Double-clicking checksum files now opens them here (%d kinds)."), n) : L("macOS didn't accept the change; use Finder's Get Info › Open with.")
                }
                Spacer()
            }
            note(Lf(L("For .sha256, .md5, .sfv and %d other kinds. You can change it back in Finder's Get Info."), ChecksumFile.extensions.count - 3))
            Toggle(L("Hashes in capitals"), isOn: sum(\.upperCase))
            Toggle(L("Hashes in a monospaced font"), isOn: sum(\.monospaced))
            Toggle(L("Colour the results"), isOn: sum(\.colorsOn))
            if tool.settings.checksums.colorsOn {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading) {
                    ColorPicker(L("Match"), selection: hc(\.colorMatch), supportsOpacity: false)
                    ColorPicker(L("Weak match"), selection: hc(\.colorInsecure), supportsOpacity: false)
                    ColorPicker(L("Mismatch"), selection: hc(\.colorMismatch), supportsOpacity: false)
                    ColorPicker(L("Error"), selection: hc(\.colorError), supportsOpacity: false)
                }.font(.callout)
            }
            Toggle(L("A hash on the clipboard switches on the algorithms of its length"), isOn: sum(\.autoFromClipboard))
            Group {
                Toggle(L("Only when none of that length are on"), isOn: sum(\.clipboardOnlyIfNone))
                Toggle(L("And switch the others off for that window"), isOn: sum(\.clipboardOthersOff))
            }.disabled(!tool.settings.checksums.autoFromClipboard).padding(.leading, 18)
            Toggle(L("Fill the Check box from the clipboard when hashing ends"), isOn: sum(\.fillCheckFromClipboard))
            Toggle(L("Tidy pasted hashes (keep only the hash, in the list's letter case)"), isOn: sum(\.reformatPaste))
            Toggle(L("Accept a single pasted hash only"), isOn: sum(\.singleHashOnly))
            Toggle(L("Also compare with a checksum file next to each file (app.dmg.sha256)"), isOn: sum(\.sidecar))
            Toggle(L("Opening a checksum file: hash the checksum file itself too"), isOn: sum(\.hashChecksumFileToo))
            Toggle(L("Opening a checksum file: use only its algorithm when it names one"), isOn: sum(\.onlyFileAlgorithm))
            Text(L("Exported checksum files")).font(.subheadline.bold())
            Group {
                Toggle(L("Hashes in capitals"), isOn: sum(\.export.upperCase))
                Toggle(L("Unix line endings (LF)"), isOn: sum(\.export.lfOnly))
                Toggle(L("Two spaces instead of space and asterisk"), isOn: sum(\.export.doubleSpace))
                Toggle(L("Forward slashes in paths"), isOn: sum(\.export.forwardSlashes))
                Toggle(L("Comment lines naming the algorithm (.hash files)"), isOn: sum(\.export.corzComments))
                Toggle(L("A first line naming the app and version"), isOn: sum(\.export.banner))
                Toggle(L("With the date and time (UTC)"), isOn: sum(\.export.bannerDate)).disabled(!tool.settings.checksums.export.banner).padding(.leading, 18)
            }
            Toggle(L("Offer VirusTotal lookups"), isOn: Binding(get: { !tool.settings.checksums.lookupDisabled }, set: { v in tool.updateChecksums { $0.lookupDisabled = !v } }))
            if tool.settings.checksums.lookupConsent { Button(L("Ask Again Before Looking Up")) { tool.updateChecksums { $0.lookupConsent = false } }.buttonStyle(.link) }
        }
    }

    func hc(_ kp: WritableKeyPath<ChecksumSettings, String>) -> Binding<Color> {
        Binding(get: { Color(nsColor: NSColor(hex: tool.settings.checksums[keyPath: kp])) },
                set: { c in tool.updateChecksums { $0[keyPath: kp] = (NSColor(c).usingColorSpace(.sRGB) ?? .gray).hexString } })
    }

    var linksCard: some View {
        Card(L("Command line and links"), symbol: "terminal") {
            ForEach(FileToolsCLI.actions, id: \.name) { a in
                VStack(alignment: .leading, spacing: 1) {
                    Text("run filetools \(a.name) \(a.arguments)").font(.system(.caption, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
                    Text(a.summary).font(.caption).foregroundStyle(.secondary)
                }
            }
            note(Lf(L("Links: %@://run/filetools/convert?preset=Small&files=/path/a.heic&x-success=… calls back with the results."), AppInfo.scheme))
        }
    }
}
