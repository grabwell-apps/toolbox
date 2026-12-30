import AppKit
import SwiftUI
import ToolboxCore

/// File Tools' windows and settings page drawn off-screen with sample files from the scratch folder.
extension Snapshot {
    static func fileToolsSnapshots(_ tool: FileToolsTool, model: AppModel, c: AppController, root: URL,
                                   save: (AnyView, String, CGFloat, CGFloat?) -> Void, settings: (String, String, CGFloat, CGFloat) -> Void) {
        let fm = FileManager.default
        if !tool.active { _ = model.setEnabled("filetools", true) }
        model.settings.enabled["filetools/automation"] = true
        tool.partsChanged()
        tool.updateImages { $0.tiles = [DropTile(name: "Web", presets: ["small", "medium"]), DropTile(name: "Phone", presets: ["phone"], color: "#10B981")] }

        settings("filetools", "settings-filetools-laptop", 1100, 720)
        settings("filetools", "settings-filetools-min", 480, 480)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("filetools")!, wide: false).padding(24)), "page-filetools-narrow-full", 480, nil)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("filetools")!, wide: true).padding(24)), "page-filetools-wide-full", 900, nil)

        // Batch rename with a few files, one clash and a counter.
        let dir = root.appendingPathComponent("Snap Files")
        try? fm.createDirectory(at: dir.appendingPathComponent("Album"), withIntermediateDirectories: true)
        for n in ["Holiday 001.jpg", "Holiday 002.jpg", "Holiday 003.jpg", "Notes.txt", "Album/Holiday 004.jpg", "Trip 1.jpg"] {
            SelfTest.writePNG(dir.appendingPathComponent(n), 40, 30)
        }
        let rm = tool.renameModel
        rm.clear()
        rm.add([dir])
        var o = RenameOptions()
        o.search = "Holiday"; o.replace = "Trip ${start=1}"
        rm.options = o
        let rename = RenameView(model: rm, tool: tool, close: {})
        save(AnyView(rename), "rename-laptop", 1100, 680)
        save(AnyView(rename), "rename-min", 720, 460)
        o.useRegex = true; o.search = "(Holiday"
        rm.options = o
        save(AnyView(rename), "rename-regex-error", 900, 560)
        o = RenameOptions(); o.mode = .text
        rm.options = o
        save(AnyView(rename), "rename-text-mode", 900, 560)

        // Resize and convert: the input page, then a results page with one failure.
        let r = ImageRunner(tool: tool)
        r.add([dir.appendingPathComponent("Holiday 001.jpg"), dir.appendingPathComponent("Holiday 002.jpg"), dir.appendingPathComponent("Album")])
        let images = ImageView(runner: r, tool: tool, close: {})
        save(AnyView(images), "images-input", 540, 660)
        save(AnyView(images), "images-min", 460, 420)
        r.presetID = "small"
        r.makePreview()
        save(AnyView(images), "images-preview", 540, 660)
        r.preview = nil
        r.presetID = "custom"
        save(AnyView(images), "images-custom", 540, 660)
        let missing = dir.appendingPathComponent("Trip 1.jpg")
        r.items = [ImageItem(url: dir.appendingPathComponent("Holiday 001.jpg")), ImageItem(url: missing)]
        try? fm.removeItem(at: missing)
        r.start(preset: ImagePreset(id: "snap", name: "Small", fit: .fit, width: 20, height: 20))
        save(AnyView(images), "images-results", 540, 560)

        // Checksums of two files, with a pasted hash that matches.
        let cm = ChecksumModel(tool: tool)
        cm.open([dir.appendingPathComponent("Notes.txt"), dir.appendingPathComponent("Holiday 002.jpg")])
        if let first = cm.lines.first(where: { $0.algorithm == .sha256 }) { cm.check = first.hash }
        let sums = ChecksumView(model: cm, tool: tool, close: {})
        save(AnyView(sums), "checksums", 760, 480)
        save(AnyView(sums), "checksums-min", 520, 360)

        if let t = tool.templates().first(where: { !$0.isFolder }) {
            save(AnyView(NewFilePanel(template: t, folder: dir, done: { _ in })), "new-file", 440, 170)
        }
        save(AnyView(ImagePresetEditor(tool: tool, preset: tool.settings.images.presets[0], done: {})), "preset-editor", 520, 620)
        save(AnyView(ImagePresetEditor(tool: tool, preset: tool.settings.images.presets[0], done: {})), "preset-editor-small", 440, 420)
        save(AnyView(DropZonesView(tool: tool)), "drop-zones", 360, 220)

        // Round A: queue groups, progress, crop, colours, metadata.
        SelfTest.writeJPEG(dir.appendingPathComponent("Beach.jpg"), 1600, 1000)
        SelfTest.writeJPEG(dir.appendingPathComponent("Harbour.jpg"), 1200, 900)
        let g = ImageRunner(tool: tool)
        g.add([dir.appendingPathComponent("Beach.jpg"), dir.appendingPathComponent("Harbour.jpg"), dir.appendingPathComponent("Holiday 001.jpg"), dir.appendingPathComponent("Notes.txt")])
        tool.updateImages { $0.groupOptions = [ImageGroupKind.photos.rawValue: GroupOptions(presetID: "small")] }
        let gv = ImageView(runner: g, tool: tool, close: {})
        save(AnyView(gv), "images-groups", 540, 660)
        save(AnyView(gv), "images-groups-min", 460, 420)
        save(AnyView(GroupOptionsView(runner: g, tool: tool, kind: .photos).padding(14).frame(width: 340)), "images-group-options", 340, nil)
        g.page = .progress; g.running = true; g.paused = true
        g.items[0].state = .done; g.items[1].state = .working; g.items[1].startedAt = Date()
        save(AnyView(gv), "images-progress", 540, 660)
        g.running = false; g.paused = false
        tool.updateImages { $0.groupOptions = [:] }
        let crop = CropModel(url: dir.appendingPathComponent("Beach.jpg"), start: CropRect(), aspect: .r16x9)
        crop.viewSize = CGSize(width: 860, height: 500); crop.zoom = crop.fitZoom
        save(AnyView(CropView(model: crop, tool: tool, close: {})), "crop-laptop", 860, 620)
        crop.viewSize = CGSize(width: 600, height: 320); crop.zoom = crop.fitZoom
        save(AnyView(CropView(model: crop, tool: tool, close: {})), "crop-min", 600, 440)
        tool.updateImages { $0.look = .instant; $0.filters = [FilterStep(.vibrance), FilterStep(.temperature)] }
        let adj = AdjustModel(tool: tool, source: nil)
        save(AnyView(AdjustView(model: adj, tool: tool, choices: [dir.appendingPathComponent("Beach.jpg")], close: {})), "adjust-laptop", 900, 580)
        save(AnyView(AdjustView(model: adj, tool: tool, choices: [], close: {})), "adjust-min", 680, 440)
        tool.updateImages { $0.look = .none; $0.filters = [] }
        let meta = MetadataModel(url: dir.appendingPathComponent("Beach.jpg"))
        meta.add("title"); meta.values["title"] = "Beach at noon"; meta.add("keywords"); meta.values["keywords"] = "sea, sand, sun"; meta.add("rating"); meta.values["rating"] = "4"
        save(AnyView(MetadataView(model: meta, tool: tool, close: {})), "metadata", 560, 480)
        save(AnyView(MetadataView(model: meta, tool: tool, close: {})), "metadata-min", 460, 340)
        try? fm.removeItem(at: dir)
    }
}
