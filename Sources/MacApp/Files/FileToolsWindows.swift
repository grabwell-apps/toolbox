import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// Asks for the new item's name before it is made (Finder has no way to start its own rename for us).
struct NewFilePanel: View {
    let template: TemplateEntry
    let folder: URL
    var done: (String?) -> Void
    @State private var name: String

    init(template: TemplateEntry, folder: URL, done: @escaping (String?) -> Void) {
        self.template = template; self.folder = folder; self.done = done
        _name = State(initialValue: template.newName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Lf(L("New item in “%@”"), folder.lastPathComponent)).font(.headline)
            TextField(L("Name"), text: $name).textFieldStyle(.roundedBorder).onSubmit { done(name) }
                .accessibilityLabel(L("Name"))
            Text(L("A number is added if the name is taken.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("Cancel")) { done(nil) }.keyboardShortcut(.cancelAction)
                Button(L("Create")) { done(name) }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
    }
}

/// Drop zones: a small floating window of coloured tiles; files dropped on a tile are converted at once.
enum DropZonesPanel {
    static var panel: NSPanel?

    static func show(tool: FileToolsTool, controller: AppController) {
        if System.selfTest { return System.record("window dropzones") }
        if let p = panel { p.orderFront(nil); return }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 220),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel, .fullSizeContentView],
                        backing: .buffered, defer: false)
        p.title = L("Drop Zones")
        p.titlebarAppearsTransparent = true
        p.isFloatingPanel = true
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.contentMinSize = NSSize(width: 150, height: 100)
        p.contentView = NSHostingView(rootView: DropZonesView(tool: tool))
        p.setFrameAutosaveName("Toolbox.dropzones")
        p.center()
        p.orderFront(nil)
        panel = p
    }
}

struct DropZonesView: View {
    @ObservedObject var tool: FileToolsTool
    @State private var targeted: String?

    var columns: [GridItem] {
        switch tool.settings.images.tilesLayout {
        case .row: return Array(repeating: GridItem(.flexible(minimum: 60), spacing: 8), count: max(1, tool.settings.images.tiles.count))
        case .column: return [GridItem(.flexible(minimum: 60))]
        case .grid: return [GridItem(.adaptive(minimum: 110), spacing: 8)]
        }
    }

    var body: some View {
        ScrollView {
            if tool.settings.images.tiles.isEmpty {
                Text(L("Make drop zones in Settings › File Tools.")).foregroundStyle(.secondary).padding()
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(tool.settings.images.tiles) { t in
                    VStack(spacing: 4) {
                        Text(t.name).font(.headline).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.center)
                        Text(t.presets.compactMap { id in tool.settings.images.preset(id: id)?.name }.joined(separator: ", "))
                            .font(.caption2).foregroundStyle(.white.opacity(0.85)).lineLimit(2).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 70)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: NSColor(hex: t.color)).opacity(targeted == t.id ? 1 : 0.85)))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white, lineWidth: targeted == t.id ? 3 : 0))
                    .onDrop(of: [.fileURL], isTargeted: Binding(get: { targeted == t.id }, set: { targeted = $0 ? t.id : nil })) { providers in
                        FileDrops.load(providers) { urls in for p in t.presets { tool.convert(urls, presetID: p) } }
                        return true
                    }
                    .accessibilityLabel(Lf(L("Drop zone %@"), t.name))
                }
            }
            .padding(10)
            .padding(.top, 14)
        }
    }
}

/// Editing one picture preset; Save stays off while anything is wrong.
struct ImagePresetEditor: View {
    @ObservedObject var tool: FileToolsTool
    @State var preset: ImagePreset
    var done: () -> Void
    @State private var folderText: String

    init(tool: FileToolsTool, preset: ImagePreset, done: @escaping () -> Void) {
        self.tool = tool; self.done = done
        _preset = State(initialValue: preset)
        _folderText = State(initialValue: preset.folder.joined(separator: " / "))
    }

    var problems: [String] { ImagePreset.problems(preset, among: tool.settings.images.presets) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Picture preset")).font(.headline)
            TextField(L("Name"), text: $preset.name).textFieldStyle(.roundedBorder)
            TextField(L("Folder (submenu); “/” for one inside another"), text: $folderText).textFieldStyle(.roundedBorder)
                .onChange(of: folderText) { _, v in preset.folder = v.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            Toggle(L("Change the size"), isOn: $preset.resize)
            if preset.resize {
                Picker(L("Fit"), selection: $preset.fit) { ForEach(FitMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                HStack {
                    NumberBox(title: L("Width"), value: $preset.width)
                    Text("×")
                    NumberBox(title: L("Height"), value: $preset.height)
                    Picker(L("Unit"), selection: $preset.unit) { ForEach(SizeUnit.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
                }
            } else {
                HStack {
                    Text(L("Scale")).font(.callout)
                    Slider(value: Binding(get: { preset.scale }, set: { preset.scale = ImageSizing.snap($0) }), in: 7.5...1600)
                    Text(String(format: "%@ %%", ImagePreset.num(preset.scale))).font(.callout.monospacedDigit()).frame(width: 60, alignment: .trailing)
                }
            }
            Picker(L("Format"), selection: $preset.format) { ForEach(ImageCodecs.outputFormats, id: \.self) { Text($0.title).tag($0) } }
            if preset.format.isLossy || preset.format == .same {
                LabeledSlider(title: L("Quality (0 = the format's default)"), value: Binding(get: { Double(preset.quality) }, set: { preset.quality = Int($0) }), range: 0...100, step: 5)
            }
            Picker(L("Rotate"), selection: $preset.rotation) { ForEach(ImageRotation.allCases, id: \.self) { Text($0.title).tag($0) } }
            HStack { Toggle(L("Flip horizontally"), isOn: $preset.flipHorizontal); Toggle(L("Flip vertically"), isOn: $preset.flipVertical) }
            TextField(L("Output template (optional), e.g. {folder}/Small/{name}.{outext}"), text: $preset.outputTemplate).textFieldStyle(.roundedBorder)
            Text(example).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            Picker(L("Afterwards, the original"), selection: Binding(get: { preset.afterSuccess ?? .keep }, set: { preset.afterSuccess = $0 == .keep ? nil : $0 })) {
                ForEach(OriginalHandling.allCases.filter { $0 != .moveToFolder }, id: \.self) { Text($0.title).tag($0) }
            }
            ForEach(problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red) }
            HStack {
                if preset.builtIn, let original = ImagePreset.defaults().first(where: { $0.id == preset.id }) {
                    Button(L("Reset to Built-in")) { preset = original; folderText = original.folder.joined(separator: " / ") }
                }
                Spacer()
                Button(L("Cancel")) { done() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) {
                    tool.updateImages { s in
                        if let i = s.presets.firstIndex(where: { $0.id == preset.id }) { s.presets[i] = preset } else { s.presets.append(preset) }
                    }
                    done()
                }.keyboardShortcut(.defaultAction).disabled(!problems.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 460)
    }

    /// A live example: photo.heic → what this preset writes.
    var example: String {
        let input = URL(fileURLWithPath: NSHomeDirectory() + "/Pictures/photo.heic")
        let (f, _) = ImageProcessor.outputFormat(for: input, preset: preset, settings: tool.settings.images)
        let ext = ImageProcessor.outputExtension(f, input: input, settings: tool.settings.images)
        let job = ImageJob(preset: preset, settings: tool.settings.images)
        guard let u = try? ImageProcessor.outputURL(input: input, base: nil, job: job, ext: ext, actualW: 1920, actualH: 1080) else {
            return L("The output template can't be used.")
        }
        return Lf(L("Example: photo.heic → %@"), (u.path as NSString).abbreviatingWithTildeInPath)
    }
}
