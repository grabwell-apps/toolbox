import AppKit
import ImageIO
import SwiftUI
import ToolboxCore

/// The duplicate finder's sidebar: a ring of the duplicate space by category with the total in the middle, the
/// quick "clean up safe ones" button, and the categories (each explained in its tooltip).
struct DupSidebar: View {
    @ObservedObject var session: DupSession

    var body: some View {
        let r = session.results
        let sum = r.summary()
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                DupRing(results: r, style: session.tool.settings.space.sizeStyle).frame(height: 130).frame(maxWidth: .infinity)
                Button(L("Clean Up Safe Ones")) { session.cleanSafeOnes() }
                    .frame(maxWidth: .infinity)
                    .disabled(r.safeOnes().isEmpty || session.busy)
                    .help(L("Moves only byte-for-byte copies to the Trash: never a kept copy, a Reference file or a hard link. Everything else waits for your review."))
                Button(L("Review Results")) { session.category = nil; session.dupesOnly = false }.frame(maxWidth: .infinity)
                Divider()
                row(nil, title: L("All duplicates"), groups: r.groups.count, bytes: r.duplicateBytes, help: L("Every group found."))
                ForEach(sum, id: \.0) { c in row(c.0, title: c.0.title, groups: c.groups, bytes: c.bytes, help: c.0.help) }
            }
            .padding(10)
        }
    }

    func row(_ c: DupResults.Category?, title: String, groups: Int, bytes: Int64, help: String) -> some View {
        Button { session.category = c } label: {
            HStack(spacing: 6) {
                Circle().fill(c.map(DupRing.colour) ?? .secondary).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).lineLimit(1)
                    Text(Lf(L("%d groups · %@"), groups, session.size(bytes))).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(session.category == c ? Color.accentColor.opacity(0.18) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Ring chart of the duplicate space per category, total in the middle.
struct DupRing: View {
    let results: DupResults
    let style: SizeStyle

    static func colour(_ c: DupResults.Category) -> Color {
        switch c {
        case .folders: return .brown
        case .apps: return .indigo
        case .archives: return .gray
        case .audio: return .pink
        case .movies: return .purple
        case .documents: return .blue
        case .photos: return .green
        case .other: return .teal
        case .similar: return .orange
        case .lessPreferable: return .red
        }
    }

    var body: some View {
        let parts = results.ring()
        ZStack {
            if parts.isEmpty { Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 16) }
            ForEach(Array(segments(parts).enumerated()), id: \.offset) { _, s in
                Circle().trim(from: s.from, to: s.to).stroke(DupRing.colour(s.category), style: StrokeStyle(lineWidth: 16)).rotationEffect(.degrees(-90))
                    .help("\(s.category.title): \(SizeText.format(s.bytes, style: style))")
            }
            VStack(spacing: 0) {
                Text(SizeText.format(results.duplicateBytes, style: style)).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
                Text(L("in duplicates")).font(.caption2).foregroundStyle(.secondary)
            }.padding(22)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Lf(L("%@ in duplicates"), SizeText.format(results.duplicateBytes, style: style)))
    }

    func segments(_ parts: [(DupResults.Category, bytes: Int64, fraction: Double)]) -> [(category: DupResults.Category, from: Double, to: Double, bytes: Int64)] {
        var start = 0.0
        return parts.map { p in
            defer { start += p.fraction }
            return (p.0, start, start + p.fraction - (parts.count > 1 ? 0.004 : 0), p.bytes)
        }
    }
}

/// The preview pane: the selected file and its group's kept copy side by side (pictures with zoom), and their
/// details with differing values in bold red.
struct DupPreviewPane: View {
    @ObservedObject var session: DupSession
    let file: Int

    var body: some View {
        let r = session.results
        let keptIndex = r.group(of: file).map { r.groups[$0].keep } ?? file
        let isKept = keptIndex == file
        let left = session.swapped && !isKept ? keptIndex : file
        let right = session.swapped && !isKept ? file : keptIndex
        let extra = DupFileExtras.read(r.files[file].path)
        let keptExtra = isKept ? [:] : DupFileExtras.read(r.files[keptIndex].path)
        let details = r.details(file, extra: extra, keptExtra: keptExtra, style: session.tool.settings.space.sizeStyle)
        let a = DupPicture.load(r.files[left].path), b = isKept ? nil : DupPicture.load(r.files[right].path)
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    picture(a, title: left == keptIndex ? L("Kept copy") : L("Selected"))
                    if !isKept { picture(b, title: right == keptIndex ? L("Kept copy") : L("Selected")) }
                }
                zoomBar(a, b, isKept: isKept)
            }
            .padding(6)
            .frame(minWidth: 220, maxWidth: .infinity)
            Divider()
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                    GridRow {
                        Text("").gridColumnAlignment(.trailing)
                        Text(L("This file")).font(.caption.bold())
                        if !isKept { Text(L("Kept copy")).font(.caption.bold()) }
                    }
                    ForEach(Array(details.enumerated()), id: \.offset) { _, d in
                        GridRow {
                            Text(d.label).font(.caption).foregroundStyle(.secondary)
                            Text(d.value).font(.caption.weight(d.differs ? .bold : .regular)).foregroundStyle(d.differs ? .red : .primary).lineLimit(2).textSelection(.enabled)
                            if !isKept { Text(d.kept).font(.caption).lineLimit(2).textSelection(.enabled) }
                        }
                    }
                }
                .padding(8)
                if !isKept && !details.contains(where: \.differs) { Text(L("No differences")).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8) }
            }
            .frame(minWidth: 240, idealWidth: 340, maxWidth: 420)
        }
    }

    @ViewBuilder func picture(_ p: DupPicture?, title: String) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            GeometryReader { g in
                if let p {
                    let scale = session.zoom ?? PreviewZoom.fit(p.size, in: g.size)
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: p.image).resizable().interpolation(.medium)
                            .frame(width: p.size.width * scale, height: p.size.height * scale)
                            .frame(minWidth: g.size.width, minHeight: g.size.height)
                    }
                } else {
                    Image(nsImage: DupPicture.icon(session.results.files[file].path)).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 64, maxHeight: 64)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color(nsColor: .underPageBackgroundColor))
        }
    }

    func zoomBar(_ a: DupPicture?, _ b: DupPicture?, isKept: Bool) -> some View {
        let together = isKept || (a != nil && b != nil && PreviewZoom.canZoomTogether(a!.size, b!.size))
        let current = session.zoom ?? 1
        return HStack(spacing: 6) {
            Button { session.zoom = PreviewZoom.zoomOut(current) } label: { Image(systemName: "minus.magnifyingglass") }.accessibilityLabel(L("Zoom Out"))
            Text(session.zoom.map { "\(Int(($0 * 100).rounded())) %" } ?? L("Fitted")).font(.caption.monospacedDigit()).frame(width: 52)
            Button { session.zoom = PreviewZoom.zoomIn(current) } label: { Image(systemName: "plus.magnifyingglass") }.accessibilityLabel(L("Zoom In"))
            Button(L("Fit")) { session.zoom = nil }.disabled(session.zoom == nil)
            Button("100 %") { session.zoom = 1 }
            if !isKept { Toggle(L("Swap"), isOn: $session.swapped).toggleStyle(.button).help(L("Show the kept copy where the selected file is")) }
        }
        .controlSize(.small)
        .buttonStyle(.borderless)
        .disabled(a == nil)
        .greyed(!together && session.zoom != nil)
        .help(together ? "" : L("The pictures have different sizes: zoom applies to each separately."))
    }
}

/// A picture for the preview pane, read at a bounded size.
struct DupPicture {
    let image: NSImage
    let size: CGSize

    static func load(_ path: String) -> DupPicture? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              var w = props[kCGImagePropertyPixelWidth] as? Int, var h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        if let o = props[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&w, &h) }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2400]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return DupPicture(image: NSImage(cgImage: cg, size: NSSize(width: w, height: h)), size: CGSize(width: w, height: h))
    }

    static func icon(_ path: String) -> NSImage { NSWorkspace.shared.icon(forFile: path) }
}
