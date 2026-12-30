import AppKit
import ImageIO
import SwiftUI
import ToolboxCore

// MARK: - Queue group header and its options

/// The header of one group in the conversion queue: collapse, count, its own options, add / clear / remove.
struct GroupHeader: View {
    @ObservedObject var runner: ImageRunner
    @ObservedObject var tool: FileToolsTool
    let kind: ImageGroupKind
    var add: () -> Void
    @State private var optionsShown = false

    var body: some View {
        let list = runner.items(of: kind)
        let done = list.filter(\.state.finished).count
        let collapsed = runner.collapsed.contains(kind)
        let own = runner.options(for: kind)
        HStack(spacing: 6) {
            Button {
                if collapsed { runner.collapsed.remove(kind) } else { runner.collapsed.insert(kind) }
            } label: { Image(systemName: collapsed ? "chevron.right" : "chevron.down").frame(width: 12) }
            .buttonStyle(.borderless).accessibilityLabel(collapsed ? L("Show the group's files") : L("Hide the group's files"))
            Label(kind.title, systemImage: kind.symbol).font(.subheadline.bold()).lineLimit(1)
            Text(done > 0 ? "\(done)/\(list.count)" : "\(list.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(own.presetID == nil ? L("Window's size") : runner.preset(for: kind).name)
                .font(.caption).foregroundStyle(own.isDefault ? Color.secondary : Color.accentColor).lineLimit(1).truncationMode(.middle)
            Button { optionsShown = true } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(.borderless).help(L("Options for this group")).accessibilityLabel(Lf(L("Options for %@"), kind.title))
                .disabled(runner.running)
                .popover(isPresented: $optionsShown) { GroupOptionsView(runner: runner, tool: tool, kind: kind).padding(14).frame(width: 340) }
            Menu {
                Button(L("Add Files…"), action: add)
                Button(L("Clear Finished")) { runner.clearFinished(kind) }.disabled(done == 0)
                Button(L("Remove All")) { runner.removeGroup(kind) }.disabled(runner.running)
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(Lf(L("More for %@"), kind.title))
        }
    }
}

/// A group's own options: size preset, folder, order; saved as a named custom group or taken from one.
struct GroupOptionsView: View {
    @ObservedObject var runner: ImageRunner
    @ObservedObject var tool: FileToolsTool
    let kind: ImageGroupKind
    @State private var saveName = ""

    func bind<T>(_ kp: WritableKeyPath<GroupOptions, T>) -> Binding<T> {
        Binding(get: { runner.options(for: kind)[keyPath: kp] }, set: { v in var o = runner.options(for: kind); o[keyPath: kp] = v; runner.setOptions(o, for: kind) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Lf(L("Options for %@"), kind.title)).font(.headline)
            Picker(L("Size"), selection: Binding(get: { runner.options(for: kind).presetID ?? "" }, set: { v in var o = runner.options(for: kind); o.presetID = v.isEmpty ? nil : v; runner.setOptions(o, for: kind) })) {
                Text(L("The window's choice")).tag("")
                Divider()
                ForEach(tool.settings.images.presets.filter(\.enabled)) { p in Text(p.path).tag(p.id) }
                Text(L("Custom")).tag("custom")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Save results to")).font(.callout)
                HStack {
                    Image(systemName: "folder")
                    Text(runner.options(for: kind).folder.isEmpty ? L("The general destination") : (runner.options(for: kind).folder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(runner.options(for: kind).folder.isEmpty ? .secondary : .primary)
                    Spacer()
                    if !runner.options(for: kind).folder.isEmpty { Button(L("Clear")) { bind(\.folder).wrappedValue = "" } }
                    Button(L("Choose…")) { if let u = System.chooseFolder(title: L("Where should this group's results go?")) { bind(\.folder).wrappedValue = u.path } }
                }.font(.callout)
            }
            Toggle(L("Convert in name order"), isOn: bind(\.sortByName))
            Divider()
            if !tool.settings.images.savedGroups.isEmpty {
                Menu(L("Use Saved Options")) {
                    ForEach(tool.settings.images.savedGroups) { g in Button(g.name) { runner.useSaved(g, for: kind) } }
                    Divider()
                    Menu(L("Delete")) {
                        ForEach(tool.settings.images.savedGroups) { g in Button(g.name) { tool.updateImages { $0.savedGroups.removeAll { $0.id == g.id } } } }
                    }
                }.fixedSize()
            }
            HStack {
                TextField(L("Name, e.g. 1080p for the web"), text: $saveName).textFieldStyle(.roundedBorder)
                Button(L("Save Options")) { runner.saveGroup(kind, name: saveName.trimmingCharacters(in: .whitespaces)); saveName = "" }
                    .disabled(saveName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                Spacer()
                Button(L("Use the Window's Options")) { runner.setOptions(GroupOptions(), for: kind) }.disabled(runner.options(for: kind).isDefault)
            }
        }
    }
}

// MARK: - Crop window

final class CropModel: ObservableObject {
    let url: URL
    let image: NSImage?
    /// Upright size in pixels.
    let width: Double, height: Double
    @Published var rect: CropRect
    @Published var aspect: CropAspect { didSet { if aspect != oldValue { applyAspect() } } }
    @Published var zoom: Double
    var viewSize = CGSize(width: 760, height: 440)

    init(url: URL, start: CropRect, aspect: CropAspect) {
        self.url = url
        var w = 0.0, h = 0.0
        var img: NSImage?
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let pw = Double(p[kCGImagePropertyPixelWidth] as? Int ?? 0), ph = Double(p[kCGImagePropertyPixelHeight] as? Int ?? 0)
            let o = p[kCGImagePropertyOrientation] as? Int ?? 1
            (w, h) = o >= 5 && o <= 8 ? (ph, pw) : (pw, ph)
            if let t = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                    kCGImageSourceThumbnailMaxPixelSize: 2400] as CFDictionary) {
                img = NSImage(cgImage: t, size: NSSize(width: t.width, height: t.height))
            }
        }
        width = max(1, w); height = max(1, h); image = img
        self.aspect = aspect
        let ratio = aspect.ratio(originalW: max(1, w), originalH: max(1, h))
        rect = start.isEmpty ? CropMath.initial(width: max(1, w), height: max(1, h), ratio: ratio) : CropMath.clamp(start, width: max(1, w), height: max(1, h))
        zoom = 1
        zoom = fitZoom
    }

    var ratio: Double? { aspect.ratio(originalW: width, originalH: height) }
    var fitZoom: Double { max(0.01, min((viewSize.width - 40) / width, (viewSize.height - 40) / height, 4)) }
    var zoomText: String { Lf(L("Zoom %d %%"), Int((zoom * 100).rounded())) }
    func applyAspect() { rect = CropMath.fit(rect.isEmpty ? CropMath.initial(width: width, height: height, ratio: nil) : rect, ratio: ratio, width: width, height: height) }
    func zoomBy(_ k: Double) { zoom = max(0.02, min(8, zoom * k)) }
    func whole() { rect = CropMath.initial(width: width, height: height, ratio: ratio) }
    var isWhole: Bool { rect.x == 0 && rect.y == 0 && rect.width == width && rect.height == height }

    func set(_ kp: WritableKeyPath<CropRect, Double>, _ v: Double) {
        var r = rect; r[keyPath: kp] = v
        if let k = ratio {
            if kp == \CropRect.width { r.height = r.width / k } else if kp == \CropRect.height { r.width = r.height * k }
        }
        rect = CropMath.clamp(r, width: width, height: height)
    }
}

/// "Cropping – <file>": the picture with handles, pixel rulers, zoom, aspect menu, numeric fields and saved crops.
struct CropView: View {
    @ObservedObject var model: CropModel
    @ObservedObject var tool: FileToolsTool
    var close: () -> Void
    @State private var dragStart: CropRect?
    @State private var cropName = ""
    @State private var naming = false
    static let ruler: CGFloat = 18

    var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(.horizontal, 12).padding(.vertical, 8).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView([.horizontal, .vertical]) { canvas.padding(12) }
                .frame(minWidth: 240, idealWidth: 500, maxWidth: .infinity, minHeight: 160, idealHeight: 320, maxHeight: .infinity)
                .background(GeometryReader { geo in
                    Color(nsColor: .underPageBackgroundColor)
                        .onAppear { model.viewSize = geo.size }
                        .onChange(of: geo.size) { _, s in model.viewSize = s }
                })
            Divider()
            bottom.padding(12).fixedSize(horizontal: false, vertical: true)
        }
        .background(Button("") { close() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0))
    }

    var toolbar: some View {
        HStack(spacing: 8) {
            Picker(L("Aspect"), selection: $model.aspect) { ForEach(CropAspect.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            Menu(L("Saved Crops")) {
                ForEach(tool.settings.images.savedCrops) { c in
                    Button("\(c.name) (\(Int(c.width)) × \(Int(c.height)))") { model.aspect = c.aspect; model.rect = CropMath.clamp(c.rect, width: model.width, height: model.height) }
                }
                if !tool.settings.images.savedCrops.isEmpty { Divider() }
                Button(L("Save This Crop…")) { naming = true }
                if !tool.settings.images.savedCrops.isEmpty {
                    Menu(L("Delete")) {
                        ForEach(tool.settings.images.savedCrops) { c in Button(c.name) { tool.updateImages { $0.savedCrops.removeAll { $0.id == c.id } } } }
                    }
                }
            }.fixedSize()
            .popover(isPresented: $naming) {
                HStack {
                    TextField(L("Name of the crop"), text: $cropName).textFieldStyle(.roundedBorder).frame(width: 200)
                    Button(L("Save")) {
                        let n = cropName.trimmingCharacters(in: .whitespaces)
                        tool.updateImages { s in s.savedCrops.removeAll { $0.name == n }; s.savedCrops.append(NamedCrop(name: n, rect: model.rect, aspect: model.aspect)) }
                        cropName = ""; naming = false
                    }.disabled(cropName.trimmingCharacters(in: .whitespaces).isEmpty)
                }.padding(12)
            }
            Spacer(minLength: 8)
            Button { model.zoomBy(1 / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }.accessibilityLabel(L("Zoom Out")).keyboardShortcut("-")
            Text(model.zoomText).font(.callout.monospacedDigit()).frame(minWidth: 76)
            Button { model.zoomBy(1.25) } label: { Image(systemName: "plus.magnifyingglass") }.accessibilityLabel(L("Zoom In")).keyboardShortcut("=")
            Button(L("Fit")) { model.zoom = model.fitZoom }.keyboardShortcut("0")
            Button("100 %") { model.zoom = 1 }
        }
    }

    var canvas: some View {
        let z = model.zoom
        let w = model.width * z, h = model.height * z
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: Self.ruler, height: Self.ruler)
                RulerView(length: model.width, zoom: z, horizontal: true).frame(width: w, height: Self.ruler)
            }
            HStack(alignment: .top, spacing: 0) {
                RulerView(length: model.height, zoom: z, horizontal: false).frame(width: Self.ruler, height: h)
                ZStack(alignment: .topLeading) {
                    if let i = model.image { Image(nsImage: i).resizable().interpolation(.medium).frame(width: w, height: h) }
                    else { Rectangle().fill(Color.secondary.opacity(0.2)).frame(width: w, height: h) }
                    overlay(z)
                }
                .frame(width: w, height: h)
                .accessibilityLabel(L("Picture with the crop rectangle"))
            }
        }
    }

    func overlay(_ z: Double) -> some View {
        let r = CGRect(x: model.rect.x * z, y: model.rect.y * z, width: model.rect.width * z, height: model.rect.height * z)
        let full = CGRect(x: 0, y: 0, width: model.width * z, height: model.height * z)
        return ZStack(alignment: .topLeading) {
            Path { p in p.addRect(full); p.addRect(r) }.fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
            Path { p in
                for k in 1...2 {
                    let x = r.minX + r.width * Double(k) / 3, y = r.minY + r.height * Double(k) / 3
                    p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
                    p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y))
                }
            }.stroke(Color.white.opacity(0.5), lineWidth: 0.5)
            Rectangle().strokeBorder(Color.white, lineWidth: 1.5).frame(width: max(1, r.width), height: max(1, r.height))
                .contentShape(Rectangle()).offset(x: r.minX, y: r.minY)
                .gesture(drag(.move, z))
                .onHover { inside in if inside { NSCursor.openHand.push() } else { NSCursor.pop() } }
            ForEach(Array(handles(r).enumerated()), id: \.offset) { _, hp in
                RoundedRectangle(cornerRadius: 2).fill(Color.white).overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.black.opacity(0.5)))
                    .frame(width: 10, height: 10).offset(x: hp.1.x - 5, y: hp.1.y - 5)
                    .gesture(drag(hp.0, z))
                    .accessibilityHidden(true)
            }
        }
    }

    func handles(_ r: CGRect) -> [(CropHandle, CGPoint)] {
        [(.topLeft, CGPoint(x: r.minX, y: r.minY)), (.top, CGPoint(x: r.midX, y: r.minY)), (.topRight, CGPoint(x: r.maxX, y: r.minY)),
         (.right, CGPoint(x: r.maxX, y: r.midY)), (.bottomRight, CGPoint(x: r.maxX, y: r.maxY)), (.bottom, CGPoint(x: r.midX, y: r.maxY)),
         (.bottomLeft, CGPoint(x: r.minX, y: r.maxY)), (.left, CGPoint(x: r.minX, y: r.midY))]
    }

    func drag(_ h: CropHandle, _ z: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if dragStart == nil { dragStart = model.rect }
                model.rect = CropMath.drag(dragStart!, handle: h, dx: v.translation.width / z, dy: v.translation.height / z, ratio: model.ratio,
                                           width: model.width, height: model.height)
            }
            .onEnded { _ in dragStart = nil }
    }

    var bottom: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack { fields; Spacer(); actions }
                VStack(alignment: .leading, spacing: 8) { fields; HStack { Spacer(); actions } }
            }
            Text(Lf(L("The crop applies to every picture of the job, in pixels from the top left of the upright picture (this one is %d × %d)."),
                        Int(model.width), Int(model.height))).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    var fields: some View {
        HStack(spacing: 6) {
            field("X", \.x); field("Y", \.y); field(L("W"), \.width); field(L("H"), \.height)
        }
    }

    func field(_ title: String, _ kp: WritableKeyPath<CropRect, Double>) -> some View {
        HStack(spacing: 3) {
            Text(title).font(.callout)
            NumberBox(title: title, value: Binding(get: { model.rect[keyPath: kp] }, set: { model.set(kp, $0) })).frame(width: 70)
        }
    }

    var actions: some View {
        HStack {
            Button(L("Whole Picture")) { model.whole() }.disabled(model.isWhole)
            Button(L("Cancel")) { close() }
            Button(L("Done")) {
                let r = model.isWhole ? CropRect() : model.rect
                tool.updateImages { $0.crop = r; $0.cropAspect = model.aspect }
                close()
            }.keyboardShortcut(.defaultAction)
        }
    }
}

/// Pixel marks along the top or left edge of the picture.
struct RulerView: View {
    let length: Double
    let zoom: Double
    let horizontal: Bool
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: .windowBackgroundColor)))
            let step = RulerTicks.step(pointsPerPixel: zoom)
            let minor = step / 5
            for m in RulerTicks.marks(length: length, step: minor) {
                let pos = m * zoom
                let major = (m / step).rounded() * step == m
                var p = Path()
                if horizontal { p.move(to: CGPoint(x: pos, y: size.height)); p.addLine(to: CGPoint(x: pos, y: size.height - (major ? 8 : 4))) }
                else { p.move(to: CGPoint(x: size.width, y: pos)); p.addLine(to: CGPoint(x: size.width - (major ? 8 : 4), y: pos)) }
                ctx.stroke(p, with: .color(.secondary), lineWidth: 0.5)
                if major {
                    let label = Text("\(Int(m))").font(.system(size: 8)).foregroundColor(.secondary)
                    if horizontal { ctx.draw(label, at: CGPoint(x: pos + 2, y: 1), anchor: .topLeading) }
                    else { ctx.draw(label, at: CGPoint(x: 1, y: pos + 2), anchor: .topLeading) }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Colour adjustments with a live preview

final class AdjustModel: ObservableObject {
    unowned let tool: FileToolsTool
    @Published var source: URL?
    @Published private(set) var base: CGImage?
    @Published private(set) var rendered: NSImage?
    @Published var showOriginal = false

    init(tool: FileToolsTool, source: URL?) {
        self.tool = tool
        choose(source)
    }

    /// The picture the preview uses (any picture; a drawn sample when none is given).
    func choose(_ url: URL?) {
        source = url
        if let url, let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let t = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                kCGImageSourceThumbnailMaxPixelSize: 720] as CFDictionary) {
            base = t
        } else { base = AdjustModel.sample() }
        refresh()
    }

    func refresh() {
        guard let b = base else { rendered = nil; return }
        let out = ImageProcessor.previewAdjustments(b, settings: tool.settings.images)
        rendered = NSImage(cgImage: out, size: NSSize(width: out.width, height: out.height))
    }

    /// A colourful sample (sky, grass, a sun and grey steps) so every adjustment shows.
    static func sample() -> CGImage? {
        let w = 480, h = 320
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [CGColor(red: 0.25, green: 0.55, blue: 0.95, alpha: 1), CGColor(red: 0.8, green: 0.9, blue: 1, alpha: 1)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(sky, start: CGPoint(x: 0, y: Double(h)), end: CGPoint(x: 0, y: Double(h) * 0.4), options: [])
        c.setFillColor(CGColor(red: 0.25, green: 0.6, blue: 0.25, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: Int(Double(h) * 0.4)))
        c.setFillColor(CGColor(red: 1, green: 0.8, blue: 0.2, alpha: 1)); c.fillEllipse(in: CGRect(x: 340, y: 210, width: 70, height: 70))
        for i in 0..<8 { let g = Double(i) / 7; c.setFillColor(CGColor(red: g, green: g, blue: g, alpha: 1)); c.fill(CGRect(x: 20 + i * 40, y: 20, width: 40, height: 40)) }
        return c.makeImage()
    }
}

/// Looks and filters with a live preview on a chosen picture (the same settings every job uses).
struct AdjustView: View {
    @ObservedObject var model: AdjustModel
    @ObservedObject var tool: FileToolsTool
    var choices: [URL]
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 8) {
                    ZStack {
                        Color(nsColor: .underPageBackgroundColor)
                        if let i = model.showOriginal ? model.base.map({ NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }) : model.rendered {
                            Image(nsImage: i).resizable().aspectRatio(contentMode: .fit).padding(8)
                                .accessibilityLabel(model.showOriginal ? L("Preview: original") : L("Preview: with the adjustments"))
                        }
                    }
                    HStack {
                        Picker(L("Preview"), selection: Binding(get: { model.source?.path ?? "" }, set: { p in model.choose(p.isEmpty ? nil : URL(fileURLWithPath: p)) })) {
                            Text(L("Sample picture")).tag("")
                            ForEach(choices.prefix(30), id: \.path) { u in Text(u.lastPathComponent).tag(u.path) }
                            if let s = model.source, !choices.contains(s) { Text(s.lastPathComponent).tag(s.path) }
                        }.frame(maxWidth: 260)
                        Button(L("Choose…")) { if let u = System.chooseFiles(title: L("Choose a picture for the preview"), types: ImageRunner.pictureTypes, folders: false).first { model.choose(u) } }
                        Spacer()
                        Toggle(L("Show original"), isOn: $model.showOriginal).toggleStyle(.checkbox)
                    }.padding(.horizontal, 8).padding(.bottom, 8)
                }
                .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                ScrollView { controls.padding(12) }.frame(width: 300)
            }
            Divider()
            HStack {
                Text(L("These apply to every picture of every job until you turn them off.")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Reset All")) { tool.updateImages { $0.filters = []; $0.look = .none }; model.refresh() }
                Button(L("Done")) { close() }.keyboardShortcut(.defaultAction)
            }.padding(12)
        }
        .onChange(of: tool.settings.images.filters) { _, _ in model.refresh() }
        .onChange(of: tool.settings.images.look) { _, _ in model.refresh() }
        .onChange(of: tool.settings.images.colorSwap) { _, _ in model.refresh() }
    }

    var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L("Look"), selection: Binding(get: { tool.settings.images.look }, set: { v in tool.updateImages { $0.look = v } })) {
                ForEach(ImageLook.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Text(L("Adjustments")).font(.subheadline.bold())
            ForEach(FilterKind.allCases, id: \.self) { k in FilterRow(tool: tool, kind: k) }
        }
    }
}

/// One filter: a switch, and its amount when it has one.
struct FilterRow: View {
    @ObservedObject var tool: FileToolsTool
    let kind: FilterKind
    var body: some View {
        let i = tool.settings.images.filters.firstIndex { $0.kind == kind }
        VStack(alignment: .leading, spacing: 2) {
            Toggle(kind.title, isOn: Binding(get: { i != nil }, set: { v in tool.updateImages { s in if v { s.filters.append(FilterStep(kind)) } else { s.filters.removeAll { $0.kind == kind } } } }))
            if i != nil, let r = kind.range {
                // Looked up by kind each time: the list's order changes as filters are switched on and off.
                Slider(value: Binding(get: { tool.settings.images.filters.first { $0.kind == kind }?.amount ?? kind.defaultAmount },
                                      set: { v in tool.updateImages { s in if let j = s.filters.firstIndex(where: { $0.kind == kind }) { s.filters[j].amount = v } } }), in: r)
                    .controlSize(.small).padding(.leading, 18).accessibilityLabel(Lf(L("%@ amount"), kind.title))
            }
        }
    }
}

// MARK: - Metadata editor

final class MetadataModel: ObservableObject {
    let url: URL
    @Published var values: [String: String]
    @Published var shown: [String]
    @Published var status = ""
    private(set) var original: [String: String]

    init(url: URL) {
        self.url = url
        let v = MetadataWriter.read(url)
        original = v
        values = v
        shown = MetadataTag.all.map(\.id).filter { v[$0] != nil }
    }

    var addable: [MetadataTag] { MetadataTag.all.filter { !shown.contains($0.id) } }
    func add(_ id: String) { if !shown.contains(id) { shown.append(id); values[id] = values[id] ?? "" } }
    func remove(_ id: String) { shown.removeAll { $0 == id }; values[id] = "" }
    /// Only what changed: new or edited values, and "" for removed tags.
    var changes: [String: String] {
        var out: [String: String] = [:]
        for t in MetadataTag.all {
            let now = shown.contains(t.id) ? (values[t.id] ?? "") : ""
            if now != (original[t.id] ?? "") { out[t.id] = now }
        }
        return out
    }
    func reload() { let v = MetadataWriter.read(url); original = v; values = v; shown = MetadataTag.all.map(\.id).filter { v[$0] != nil } }
}

/// Edit a picture's tags: save them into the original (its pixels aren't saved again; the old file goes to the
/// Trash) or use them for every converted result.
struct MetadataView: View {
    @ObservedObject var model: MetadataModel
    @ObservedObject var tool: FileToolsTool
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(model.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Menu(L("Add Tag")) { ForEach(model.addable) { t in Button(t.title) { model.add(t.id) } } }.fixedSize().disabled(model.addable.isEmpty)
            }
            if let n = MetadataTag.formatNote(model.url.pathExtension) { Label(n, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary) }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if model.shown.isEmpty { Text(L("This picture has none of these tags yet. Add one with Add Tag.")).foregroundStyle(.secondary).font(.callout) }
                    ForEach(model.shown, id: \.self) { id in
                        if let t = MetadataTag.tag(id) {
                            HStack {
                                Text(t.title).frame(width: 150, alignment: .leading).lineLimit(1)
                                TextField(t.isList ? L("Separated by commas") : t.title, text: Binding(get: { model.values[id] ?? "" }, set: { model.values[id] = $0 }))
                                    .textFieldStyle(.roundedBorder).accessibilityLabel(t.title)
                                Button { model.remove(id) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                                    .help(L("Remove this tag")).accessibilityLabel(Lf(L("Remove %@"), t.title))
                            }.font(.callout)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if !model.status.isEmpty { Text(model.status).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            ViewThatFits(in: .horizontal) {
                HStack { useButton; Spacer(); closeButtons }
                VStack(alignment: .trailing) { useButton; closeButtons }
            }
        }
        .padding(14)
        .background(Button("") { close() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0))
    }

    var useButton: some View {
        Button(L("Use for Converted Pictures")) {
            tool.updateImages { s in for (k, v) in model.changes { s.metadataEdit.tags[k] = v } }
            model.status = L("Converted pictures get these tags (Settings › File Tools › Results lists them).")
        }.disabled(model.changes.isEmpty).help(L("Write these tags into every result from now on"))
    }

    var closeButtons: some View {
        HStack {
            Button(L("Close")) { close() }
            Button(L("Save to Original")) {
                if let problem = tool.saveTags(model.changes, to: model.url) { model.status = problem } else { model.reload(); model.status = L("Saved. The previous file is in the Trash.") }
            }.keyboardShortcut(.defaultAction).disabled(model.changes.isEmpty)
        }
    }
}

/// Everything ImageIO reads from a picture, as text (for "Details…").
struct ImageDetailsView: View {
    let url: URL
    var text: String {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return L("macOS can't read this kind of file as a picture.") }
        var lines = [Lf(L("Type: %@"), (CGImageSourceGetType(src) as String?) ?? "?"), Lf(L("Frames: %d"), CGImageSourceGetCount(src))]
        if let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] {
            func walk(_ d: [String: Any], _ indent: String) {
                for k in d.keys.sorted() {
                    if let sub = d[k] as? [String: Any] { lines.append(indent + k + ":"); walk(sub, indent + "    ") }
                    else { lines.append(indent + k + ": " + "\(d[k]!)".replacingOccurrences(of: "\n", with: " ")) }
                }
            }
            walk(p, "")
        }
        if GainMap.read(src) != nil { lines.append(L("HDR brightness map: yes")) }
        return lines.joined(separator: "\n")
    }
    var body: some View {
        ScrollView { Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12) }
    }
}
