import AppKit
import ImageIO
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// Round A of M5: queue groups and their options, pause and resume, paste, per-file progress, the crop window,
/// colour adjustments with preview, the metadata editor, colours and bit depth, more checksum algorithms, eD2k and
/// magnet links, the default-app switch and remembered columns. Everything stays in the scratch folder.
extension SelfTest {
    static func writeJPEG(_ url: URL, _ w: Int, _ h: Int) {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(d)
    }

    static func fileToolsRoundChecks(_ model: AppModel, _ c: AppController, _ tool: FileToolsTool, _ sc: Scratch) {
        let fm = FileManager.default
        let root = sc.root.appendingPathComponent("FileToolsRound")
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        _ = model.setEnabled("filetools", true)
        System.resetRecorded()

        // Groups by kind, each with its own options.
        writeJPEG(root.appendingPathComponent("photo.jpg"), 400, 300)
        writePNG(root.appendingPathComponent("b.png"), 120, 60)
        writePNG(root.appendingPathComponent("a.png"), 100, 50)
        let r = ImageRunner(tool: tool)
        r.add([root.appendingPathComponent("photo.jpg"), root.appendingPathComponent("b.png"), root.appendingPathComponent("a.png")])
        check(r.groupKinds == [.photos, .graphics], "the queue groups files by kind: \(r.groupKinds)")
        check(r.items[0].pixelW == 400 && r.items[0].details.contains("400 × 300") && r.items[0].details.contains("JPEG"), "cards show pixel size, file size and format: \(r.items[0].details)")
        check(r.thumbnails.count == 3, "cards get thumbnails")
        let out = root.appendingPathComponent("Photos Out")
        r.setOptions(GroupOptions(presetID: "small", folder: out.path), for: .photos)
        r.setOptions(GroupOptions(sortByName: true), for: .graphics)
        check(tool.settings.images.groupOptions[ImageGroupKind.photos.rawValue]?.presetID == "small", "a group's options are kept")
        r.presetID = "custom"
        r.custom = ImagePreset(id: "custom", name: "Custom", fit: .fit, width: 50, height: 50, format: .png)
        r.pause()
        check(r.start() && r.items.allSatisfy { $0.state == .waiting } && r.paused, "Pause All holds waiting files")
        r.resume()
        check(r.items.allSatisfy { $0.state == .done }, "Resume converts them: \(r.items.map(\.message))")
        check(r.items(of: .graphics).map { $0.url.lastPathComponent } == ["a.png", "b.png"], "a group set to name order converts in name order")
        let photoOut = r.items.first { $0.kind == .photos }?.outputs.first
        check(photoOut?.deletingLastPathComponent().lastPathComponent == "Photos Out", "the photos group saves into its own folder: \(photoOut?.path ?? "none")")
        check(r.items.first { $0.kind == .graphics }?.outputs.first.flatMap(pixelSize).map { $0 == (50, 25) } == true, "other groups use the window's size")
        check(r.estimate.secondsPerMegapixel != nil, "finished files teach the per-file time estimate")
        r.saveGroup(.photos, name: "Web photos")
        check(tool.settings.images.savedGroups.contains { $0.name == "Web photos" && $0.presetID == "small" }, "a group's options save as a named group")
        r.setOptions(GroupOptions(), for: .photos)
        if let saved = tool.settings.images.savedGroups.first { r.useSaved(saved, for: .graphics) }
        check(r.options(for: .graphics).presetID == "small" && r.options(for: .photos).isDefault, "a saved group applies to any group")
        r.move(r.items[0].id, to: .other)
        check(r.groupKinds.contains(.other), "a file can move to another group")
        r.clearFinished(.graphics)
        check(r.items(of: .graphics).isEmpty, "Clear Finished in a group removes its done files")
        r.removeGroup(.other)
        check(!r.groupKinds.contains(.other), "Remove All empties a group")
        tool.updateImages { $0.groupOptions = [:]; $0.savedGroups = [] }
        // Pause then Cancel All.
        r.items = []; r.add([root.appendingPathComponent("a.png")])
        r.pause(); r.start(); r.stop()
        check(r.items.first?.state == .cancelled && !r.running && !r.paused, "Cancel All while paused cancels the waiting files")
        // Paste files copied in Finder.
        r.items = []
        System.copyFiles([root.appendingPathComponent("b.png")])
        r.paste()
        check(r.items.count == 1, "⌘V adds the files on the clipboard")
        // Schedule, change, fire.
        r.schedule(at: Date().addingTimeInterval(60))
        r.fireScheduleForTest()
        check(r.scheduled == nil && r.items.first?.state.finished == true, "a scheduled start runs the queue")

        // Crop window.
        let cm = CropModel(url: root.appendingPathComponent("photo.jpg"), start: CropRect(), aspect: .free)
        check(cm.width == 400 && cm.height == 300 && cm.isWhole, "the crop window starts with the whole picture")
        cm.aspect = .square
        check(cm.rect == CropRect(x: 50, y: 0, width: 300, height: 300), "choosing Square fits a centred square: \(cm.rect)")
        cm.set(\.width, 100)
        check(cm.rect.width == 100 && cm.rect.height == 100, "typing a width keeps the aspect")
        cm.zoomBy(2)
        check(cm.zoomText.hasSuffix("%"), "the zoom label shows the zoom")
        tool.openCrop(root.appendingPathComponent("photo.jpg"))
        check(c.windows.isVisible("image-crop") && System.didRecord("window image-crop"), "Crop… opens “Cropping – photo.jpg”")
        c.windows.forget("image-crop")
        tool.updateImages { $0.savedCrops = [NamedCrop(name: "Thumb", rect: cm.rect, aspect: .square)]; $0.crop = cm.rect }
        let cropped = ImageRunner(tool: tool)
        cropped.add([root.appendingPathComponent("photo.jpg")])
        cropped.start(preset: ImagePreset(id: "c1", name: "Crop", resize: false, format: .png))
        check(cropped.outputs.first.flatMap(pixelSize).map { $0 == (100, 100) } == true, "the crop from the window applies to the job")
        tool.updateImages { $0.crop = CropRect(); $0.savedCrops = [] }

        // Colour adjustments with a live preview.
        let am = AdjustModel(tool: tool, source: nil)
        check(am.base != nil && am.rendered != nil, "the colour window previews a sample picture when no picture is chosen")
        let plain = am.rendered?.tiffRepresentation
        tool.updateImages { $0.look = .noir; $0.filters = [FilterStep(.contrast)] }
        am.refresh()
        check(am.rendered?.tiffRepresentation != plain, "changing the look updates the preview")
        am.choose(root.appendingPathComponent("photo.jpg"))
        check(am.base?.width == 400, "any picture can be the preview")
        tool.openAdjust(preview: nil)
        check(c.windows.isVisible("image-adjust"), "Adjust Colours opens")
        c.windows.forget("image-adjust")
        tool.updateImages { $0.look = .none; $0.filters = [] }

        // Colours and bit depth.
        tool.updateImages { $0.colorHandling = .grey }
        let grey = ImageRunner(tool: tool)
        grey.add([root.appendingPathComponent("a.png")])
        grey.start(preset: ImagePreset(id: "g1", name: "Grey", resize: false, format: .png))
        let gprops = grey.outputs.first.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        check(gprops?[kCGImagePropertyColorModel] as? String == "Gray", "Colours: greyscale makes a grey picture")
        tool.updateImages { $0.colorHandling = .keep; $0.bitDepth = .sixteen }
        let deep = ImageRunner(tool: tool)
        deep.add([root.appendingPathComponent("a.png")])
        deep.start(preset: ImagePreset(id: "g2", name: "Deep", resize: false, format: .png))
        let dprops = deep.outputs.first.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        check(dprops?[kCGImagePropertyDepth] as? Int == 16, "16 bits per channel is written when chosen: \(dprops?[kCGImagePropertyDepth] ?? "none") \(deep.items.map(\.message))")
        tool.updateImages { $0.bitDepth = .asSource }
        if ImageCodecs.tiffDeflateWorks {
            tool.updateImages { $0.tiffCompression = .deflate }
            let tz = ImageRunner(tool: tool)
            tz.add([root.appendingPathComponent("a.png")])
            tz.start(preset: ImagePreset(id: "z1", name: "Zip", resize: false, format: .tiff))
            let tp = tz.outputs.first.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
            check((tp?[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFCompression] as? Int == 8, "TIFF can be written with ZIP compression")
            tool.updateImages { $0.tiffCompression = .standard }
        } else { check(!ImageCodecs.tiffCompressions.contains(.deflate), "ZIP isn't offered where ImageIO doesn't write it") }

        // Metadata editor: into the original (pixels not saved again, old file to the Trash) and into results.
        let jpg = root.appendingPathComponent("tags.jpg")
        writeJPEG(jpg, 80, 60)
        let before = try? Data(contentsOf: jpg)
        let mm = MetadataModel(url: jpg)
        mm.add("headline"); mm.values["headline"] = "Harbour at dusk"
        mm.add("keywords"); mm.values["keywords"] = "sea, boats"
        check(mm.changes == ["headline": "Harbour at dusk", "keywords": "sea, boats"], "the editor knows what changed")
        System.resetRecorded()
        check(tool.saveTags(mm.changes, to: jpg) == nil && System.didRecord("trash tags.jpg"), "Save to Original sends the old file to the Trash")
        let tags = MetadataWriter.read(jpg)
        check(tags["headline"] == "Harbour at dusk" && tags["keywords"] == "sea, boats", "the original now carries the tags: \(tags)")
        check(pixelSize(jpg).map { $0 == (80, 60) } == true && (try? Data(contentsOf: jpg)) != before, "the picture itself is unchanged in size")
        mm.reload()
        mm.remove("headline")
        check(tool.saveTags(mm.changes, to: jpg) == nil && MetadataWriter.read(jpg)["headline"] == nil, "removing a tag takes it out of the original")
        check(tool.saveTags(["title": "x"], to: URL(fileURLWithPath: "/tmp/not-scratch.jpg")) == nil && System.didRecord("tags not-scratch.jpg"), "outside the scratch folder the test only records")
        tool.updateImages { $0.metadataEdit.tags = ["city": "Lahore"] }
        let tagged = ImageRunner(tool: tool)
        tagged.add([root.appendingPathComponent("photo.jpg")])
        tagged.start(preset: ImagePreset(id: "m1", name: "Tagged", resize: false, format: .jpeg))
        check(tagged.outputs.first.map { MetadataWriter.read($0)["city"] } == "Lahore", "tags chosen for results are written into converted pictures")
        tool.updateImages { $0.metadataEdit = MetadataEdit() }
        tool.openMetadata(jpg)
        check(c.windows.isVisible("image-metadata"), "Edit Metadata opens its window")
        c.windows.forget("image-metadata")
        check(ImageDetailsView(url: jpg).text.contains("Type:"), "Details lists what ImageIO reads")

        // Checksums: every algorithm, eD2k links, default app, remembered columns.
        let abc = root.appendingPathComponent("abc.txt")
        try? Data("abc".utf8).write(to: abc)
        let keep = tool.settings.checksums.algorithms
        tool.updateChecksums { $0.algorithms = HashAlgorithm.allCases }
        let sums = ChecksumModel(tool: tool)
        sums.open([abc])
        check(sums.files.first?.hashes.count == HashAlgorithm.allCases.count, "all \(HashAlgorithm.allCases.count) algorithms hash a file")
        check(sums.files.first?.hashes[.blake3].map { Hex.string($0) } == "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85", "BLAKE3 of “abc” is right")
        tool.updateChecksums { $0.algorithms = keep }
        let link = root.appendingPathComponent("abc.ed2k")
        try? Data("ed2k://|file|abc.txt|3|A448017AAF21D8525FC10AE87AA6729D|/\n".utf8).write(to: link)
        let fromLink = ChecksumModel(tool: tool)
        fromLink.open([link])
        check(fromLink.checksumFile != nil && fromLink.summary.match == 1, "an eD2k link file checks the file it names")
        System.resetRecorded()
        check(System.makeDefaultApp(forExtensions: ChecksumFile.extensions) == ChecksumFile.extensions.count && System.didRecord("default app for"),
              "making the app the default for checksum files goes through the gateway")
        let enc = ChecksumView.encodeColumns(TableColumnCustomization<ChecksumLine>())
        check(enc != nil && ChecksumView.decodeColumns(enc!) != nil && ChecksumView.decodeColumns("") == nil, "column widths and order are saved and read back")
    }
}
