import AppKit
import SwiftUI
import ToolboxCore

// Presenter round B (app side): favourite colours 1–5 and the gradient pen (6), ⌘ selection with copy, paste and
// delete, the ⇧⌘C / ⇧⌘S crop area, the shutter sound, and the ⌃ tap that turns auto-erase on or off.

extension System {
    static let shutterFile = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Shutter.aif"
    static func playShutter() {
        if selfTest { return record("sound shutter") }
        if let s = NSSound(contentsOfFile: shutterFile, byReference: true) { s.play() } else { NSSound(named: "Pop")?.play() }
    }
}

extension DrawSession {
    func shutter() { if tool.settings.zoom.shutterSound { System.playShutter() } }

    // MARK: Colours

    func setFavourite(_ hex: String) {
        guard let c = canvas else { return }
        c.customColor = hex
        c.gradientTo = nil
        c.highlighter = false
        tool.blurPen = 0
        if c.tool == .eraser || c.tool == .text { c.tool = .pen }
        updateHint()
    }

    /// Key 6: a new random pair of bright colours each time.
    func gradientPen(hue: Double = Double.random(in: 0..<1)) {
        guard let c = canvas else { return }
        let (a, b) = PenFavourites.gradient(hue: hue)
        c.customColor = a
        c.gradientTo = b
        c.highlighter = false
        tool.blurPen = 0
        if c.tool == .eraser || c.tool == .text { c.tool = .pen }
        message(L("Gradient pen"))
        updateHint()
    }

    // MARK: ⌃ tap: auto-erase on or off

    func controlChanged(_ down: Bool) {
        guard mode == .drawing else { ctrlDownAt = nil; return }
        if down { ctrlDownAt = now; return }
        guard let t = ctrlDownAt, now - t <= AutoEraseToggle.tapSeconds else { ctrlDownAt = nil; return }
        ctrlDownAt = nil
        toggleAutoErase()
    }

    func toggleAutoErase() {
        let next = AutoEraseToggle.next(current: sessionAutoErase ?? settings.autoErase, setting: settings.autoErase)
        sessionAutoErase = next
        switch next {
        case .never: message(L("Auto-erase off"))
        case .immediately: message(L("Auto-erase on: drawings fade right away"))
        case .afterSeconds: message(Lf(L("Auto-erase on: drawings go after %d s"), max(1, settings.autoEraseSeconds)))
        }
    }

    // MARK: Selection: copy, paste

    /// ⌘C with drawings selected: the drawings themselves (to paste again) and a picture of them.
    func copySelection() {
        guard let c = canvas, !c.selection.isEmpty else { return }
        let items = c.board.items.filter { c.selection.contains($0.id) }
        let pb = System.pasteboard
        pb.clearContents()
        if let d = AnnotationClipboard.encode(items) { pb.setData(d, forType: NSPasteboard.PasteboardType(AnnotationClipboard.type)) }
        let r = DrawSelection.bounds(c.selection, items: c.board.items)
        if let rep = picture(actualSize: false), let png = crop(rep, to: r)?.representation(using: .png, properties: [:]) { pb.setData(png, forType: .png) }
        if System.selfTest { System.record("copy drawings \(items.count)") }
        message(Lf(L("Copied %d drawings"), items.count))
    }

    /// ⌘V: drawings copied in this or an earlier session come back (selected, a little offset when on top).
    func pasteDrawings() {
        guard let c = canvas else { return }
        let items = AnnotationClipboard.decode(System.pasteboard.data(forType: NSPasteboard.PasteboardType(AnnotationClipboard.type)))
        guard !items.isEmpty else { return message(L("Nothing to paste: copy drawings with ⌘ selection and ⌘C first.")) }
        let off = DrawSelection.pasteOffset(items, existing: c.board.items)
        var b = c.board
        let ids = b.paste(items, offset: off, now: now)
        c.board = b
        c.selection = ids
        message(Lf(L("Pasted %d drawings"), items.count))
        tool.drawChanged()
    }

    // MARK: ⇧⌘C / ⇧⌘S: an area first

    func startCrop(save: Bool) {
        pendingCrop = save
        message(save ? L("Drag the area to save (⎋ cancels)") : L("Drag the area to copy (⎋ cancels)"))
    }

    func finishCrop(_ r: CGRect, save: Bool) {
        guard let rep = picture(actualSize: false), let part = crop(rep, to: r) else { return message(L("No area chosen")) }
        if save { return self.save(part) }
        guard let png = part.representation(using: .png, properties: [:]) else { return }
        System.copyImage(png)
        shutter()
        message(L("Copied the area to the clipboard"))
    }

    func crop(_ rep: NSBitmapImageRep, to r: CGRect) -> NSBitmapImageRep? {
        guard let d = display, let cg = rep.cgImage else { return nil }
        let scale = Double(rep.pixelsWide) / max(1, Double(d.frame.width))
        guard let px = CropArea.pixels(r, scale: scale, limit: CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)), let part = cg.cropping(to: px) else { return nil }
        return NSBitmapImageRep(cgImage: part)
    }
}

/// Settings: the five favourite colours on keys 1–5.
struct FavouriteColoursRow: View {
    @Binding var favourites: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(L("Favourite colours (keys 1–5 while drawing; 6 is a random gradient pen)")).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L("Reset")) { favourites = PenFavourites.defaults }.disabled(favourites == PenFavourites.defaults).fixedSize()
            }
            HStack(spacing: 10) {
                ForEach(0..<5, id: \.self) { i in
                    HexColorField(title: "\(i + 1)", hex: Binding(get: { i < favourites.count ? favourites[i] : "#FFFFFF" },
                                                                 set: { v in var f = favourites; while f.count < 5 { f.append("#FFFFFF") }; f[i] = v; favourites = f }))
                        .fixedSize()
                }
                Spacer(minLength: 0)
            }
        }
    }
}
