import Foundation

/// The file formats the preview extensions take, in one table that the app, the extensions and
/// scripts/build-app.sh all read (the script copies the lines between the BEGIN and END markers into the
/// extensions' Info.plist files and the app's imported type declarations). Foundation only; compiled into the
/// extensions too.
public struct PreviewFormat: Equatable, Sendable {
    public var id: String
    public var family: PreviewFamily
    public var title: String
    /// Type identifiers macOS (or the app's imported declaration) gives these files.
    public var types: [String]
    /// Our own imported type when macOS has none ("$ID" = the app's bundle id).
    public var importedType: String?
    public var conformsTo: [String]
    public var extensions: [String]
    public var thumbnail: Bool
    /// Some macOS versions keep their own preview for this type.
    public var sometimesReserved: Bool
    /// macOS 26 and later show this type with their own built-in previewer even when ours claims it exactly ("kept"
    /// in the table; seen on macOS 27.2 for SVG, CSV and STL, and expected for TSV and OBJ, which the same built-in
    /// previewers take). No declared type or setting changes that; the Preview Sample window still shows ours.
    public var keptBySystem: Bool = false

    public func resolvedTypes(bundleID: String) -> [String] {
        types + (importedType.map { [$0.replacingOccurrences(of: "$ID", with: bundleID)] } ?? [])
    }
}

public enum PreviewFormats {
    // Columns: id | family | title | system types | imported type | conforms to | extensions | thumbnail | reserved
    // (reserved: no; yes = some macOS versions keep the type; kept = macOS 26 and later always use their own previewer)
    // FORMATS-BEGIN
    static let table = """
    markdown|markdown|Markdown|net.daringfireball.markdown|-|-|md markdown mdown mkdn mkd mdwn mdtxt mdtext|yes|no
    rmarkdown|markdown|R Markdown|-|$ID.rmarkdown|net.daringfireball.markdown public.plain-text|rmd rmarkdown|no|no
    quarto|markdown|Quarto|-|$ID.quarto|net.daringfireball.markdown public.plain-text|qmd|no|no
    mdx|markdown|MDX|-|$ID.mdx|net.daringfireball.markdown public.plain-text|mdx|no|no
    mdc|markdown|Cursor rules|-|$ID.mdc|net.daringfireball.markdown public.plain-text|mdc|no|no
    apib|markdown|API Blueprint|-|$ID.apib|net.daringfireball.markdown public.plain-text|apib|no|no
    textbundle|markdown|TextBundle|-|org.textbundle.package|com.apple.package public.composite-content|textbundle|no|no
    mermaid|markdown|Mermaid diagram|-|$ID.mermaid|public.plain-text|mermaid mmd|no|no
    code|code|Source code|public.source-code public.script public.shell-script public.css com.netscape.javascript-source public.swift-source public.c-source public.c-header public.c-plus-plus-source public.objective-c-source public.python-script public.ruby-script public.perl-script public.php-script public.assembly-source com.sun.java-source public.yaml public.log public.bash-script public.zsh-script public.csh-script public.ksh-script public.tcsh-script public.c-plus-plus-header public.objective-c-plus-plus-source public.make-source public.lex-source public.yacc-source public.fortran-source public.pascal-source public.ada-source public.swift-interface com.apple.applescript.text com.apple.metal public.module-map public.protobuf-source public.patch-file public.toml org.rust-lang.rust-script com.barebones.bbedit.rust-source org.golang.go-script com.barebones.bbedit.go-source com.microsoft.typescript com.barebones.bbedit.typescript-source org.kotlinlang.source dev.dart.dart-script org.lua.lua-source com.barebones.bbedit.lua-source org.scala-lang.scala-source org.haskell.haskell-script org.julia.julia-script com.microsoft.c-sharp org.dlang.d-source com.barebones.bbedit.toml-source org.iso.sql com.barebones.bbedit.sql-source com.barebones.bbedit.scss-source org.khronos.glsl-source|-|-|*|yes|no
    json|code|JSON|public.json|-|-|json jsonc json5 geojson webmanifest|no|yes
    xml|code|XML|public.xml|-|-|xml xsd xsl xslt rss atom|no|yes
    plist|code|Property list and strings|com.apple.property-list com.apple.xml-property-list|-|-|plist strings stringsdict entitlements|no|yes
    csv|code|CSV table|public.comma-separated-values-text|-|-|csv|no|kept
    tsv|code|TSV table|public.tab-separated-values-text|-|-|tsv tab|no|kept
    other|code|Files without a known type|public.data public.unix-executable|-|-|-|no|no
    svg|images|SVG drawing|public.svg-image|-|-|svg|yes|kept
    qoi|images|QOI picture|-|$ID.qoi|public.image public.data|qoi|yes|no
    stl|print3d|STL 3D model|public.standard-tesselated-geometry-format|-|-|stl|yes|kept
    obj|print3d|OBJ 3D model|public.geometry-definition-format|-|-|obj|yes|kept
    gcode|print3d|G-code|-|$ID.gcode|public.plain-text|gcode gco|yes|no
    bgcode|print3d|Binary G-code|-|$ID.bgcode|public.data|bgcode|yes|no
    """
    // FORMATS-END

    public static let all: [PreviewFormat] = table.split(separator: "\n").compactMap { line in
        let f = line.split(separator: "|", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
        guard f.count == 9, let fam = PreviewFamily(rawValue: f[1]) else { return nil }
        func list(_ s: String) -> [String] { s == "-" ? [] : s.split(separator: " ").map(String.init) }
        return PreviewFormat(id: f[0], family: fam, title: f[2], types: list(f[3]), importedType: f[4] == "-" ? nil : f[4],
                             conformsTo: list(f[5]), extensions: list(f[6]), thumbnail: f[7] == "yes", sometimesReserved: f[8] == "yes",
                             keptBySystem: f[8] == "kept")
    }

    public static func format(_ id: String) -> PreviewFormat? { all.first { $0.id == id } }
    public static func formats(in family: PreviewFamily) -> [PreviewFormat] { all.filter { $0.family == family } }

    /// A format's or a language's name.
    public static func title(of id: String) -> String {
        if let f = format(id) { return f.title }
        if let l = SyntaxLanguages.language(id) { return l.name }
        return id
    }

    /// The format a file belongs to, from its name (and, for files without an extension, nothing else: the caller
    /// looks at the content).
    public static func format(forFileName name: String) -> PreviewFormat {
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension
        if !ext.isEmpty, let f = all.first(where: { $0.extensions.contains(ext) }) { return f }
        if SyntaxLanguages.detect(fileName: name, firstLine: nil) != nil { return format("code")! }
        return format("other")!
    }

    /// Types macOS keeps for its own preview: a third-party extension can't take them over (shown in the app so
    /// nobody is surprised).
    public struct Reserved: Sendable { public var what: String; public var extensions: String; public var note: String }
    public static let reserved: [Reserved] = [
        Reserved(what: L("TypeScript"), extensions: ".ts .mts", note: L("macOS treats .ts as a video file (MPEG transport stream), so its own preview is used.")),
        Reserved(what: L("Web pages"), extensions: ".html .htm .xhtml", note: L("macOS always draws web pages itself.")),
        Reserved(what: L("Dart"), extensions: ".dart", note: L("Claimed by a system type that keeps the plain-text preview.")),
        Reserved(what: L("Pictures, PDF, movies and sound"), extensions: ".png .jpg .heic .pdf .mov .mp3 …", note: L("macOS's own previews are used (SVG and QOI are ours).")),
        Reserved(what: L("JSON, XML and property lists"), extensions: ".json .xml .plist", note: L("Some macOS versions keep their own plain preview for these; ours is used where macOS allows it.")),
    ]

    /// Type identifiers that always stay with macOS.
    public static let systemOnlyTypes = ["public.html", "public.mpeg-2-transport-stream", "com.adobe.pdf", "public.movie", "public.audio", "public.audiovisual-content"]
}
