import AppKit
import CoreGraphics
import CoreText
import ToolboxCore

/// File Search round A checks, on the scratch tree only: PDF and Office text, each line, several strings,
/// conversions, deleted dates, rows keeping their places, the journal's Put Back, bookmark folders and the property
/// index. Nothing outside the scratch folder is read or changed.
extension SelfTest {
    /// A small ZIP with stored members (enough for an Office file).
    static func storedZip(_ url: URL, _ entries: [(String, String)]) {
        var out = Data(), cd = Data()
        func u16(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)]) }
        func u32(_ v: Int) -> Data { var d = u16(v & 0xFFFF); d.append(u16(v >> 16 & 0xFFFF)); return d }
        for (name, text) in entries {
            let body = Data(text.utf8), n = Data(name.utf8), offset = out.count
            for p in [u32(0x04034B50), u16(20), u16(0), u16(0), u16(0), u16(0), u32(0), u32(body.count), u32(body.count), u16(n.count), u16(0), n, body] { out.append(p) }
            for p in [u32(0x02014B50), u16(20), u16(20), u16(0), u16(0), u16(0), u16(0), u32(0), u32(body.count), u32(body.count),
                      u16(n.count), u16(0), u16(0), u16(0), u16(0), u32(0), u32(offset), n] { cd.append(p) }
        }
        let at = out.count
        out.append(cd)
        for p in [u32(0x06054B50), u16(0), u16(0), u16(entries.count), u16(entries.count), u32(cd.count), u32(at), u16(0)] { out.append(p) }
        try? out.write(to: url)
    }

    static func textPDF(_ url: URL, _ text: String) {
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        ctx.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font]))
        ctx.textPosition = CGPoint(x: 20, y: 100)
        CTLineDraw(line, ctx)
        ctx.endPDFPage(); ctx.closePDF()
    }

    static func searchRoundAChecks(_ tool: SearchTool, _ h: SearchController, _ tree: URL, q: (String) -> [String]) {
        let fm = FileManager.default
        let docs = tree.appendingPathComponent("RoundA")
        try? fm.createDirectory(at: docs, withIntermediateDirectories: true)
        storedZip(docs.appendingPathComponent("plan.docx"), [("word/document.xml", "<w:document><w:body><w:p><w:r><w:t>Quarterly budget</w:t></w:r></w:p></w:body></w:document>")])
        textPDF(docs.appendingPathComponent("annual.pdf"), "Annual turnover")
        fm.createFile(atPath: docs.appendingPathComponent("tasks.txt").path, contents: Data("first line\nTODO: tidy up\nred and blue\n".utf8))
        let trash = tree.appendingPathComponent(".Trash")
        try? fm.createDirectory(at: trash, withIntermediateDirectories: true)
        fm.createFile(atPath: trash.appendingPathComponent("thrown-away.txt").path, contents: Data("x".utf8))
        let inIndex: (String) -> Bool = { p in tool.index.read { tool.index.find(p) } != nil }
        wait(10) { inIndex(docs.appendingPathComponent("tasks.txt").path) && inIndex(trash.appendingPathComponent("thrown-away.txt").path) }

        // Text inside documents, each line, several strings.
        check(q("content:budget") == ["plan.docx"], "file search: content: reads the text of Word documents")
        check(q("content:turnover") == ["annual.pdf"], "file search: content: reads the text of PDF files")
        check(q("eachline:content:=todo* ext:txt") == ["tasks.txt"] && q("content:=todo* ext:txt").isEmpty,
              "file search: eachline: tests each line on its own")
        check(q("allstrings:content:\"blue red\" ext:txt") == ["tasks.txt"] && q("allstrings:content:\"blue green\" ext:txt").isEmpty
              && q("multistring:content:\"green blue\" ext:txt") == ["tasks.txt"], "file search: allstrings: needs every word, multistring: any one")
        check(q("ungreedy:regex:^report-00.+").count == 9 && QueryParser.parse("ungreedy:regex:a(", options: MatchOptions(), syntax: SyntaxOptions()).warnings.count == 1,
              "file search: ungreedy: regular expressions, problems still reported")

        // Conversions and deleted dates.
        check(q("tostring:size:=100 ext:txt").count == 4, "file search: tostring: compares a size as text")
        check(q("tonumber:stem:>0.5 RoundA").isEmpty, "file search: tonumber: skips names without a number")
        check(q("hextonumber:stem:=0xa ext:pdf") == ["annual.pdf"], "file search: hextonumber: reads the hex digits a value starts with")
        check(q("deleted:today") == ["thrown-away.txt"], "file search: deleted: finds items put in a Trash by the date they went there")
        check(q("deleted:today tasks").isEmpty, "file search: items outside a Trash have no deleted date")

        // Rows keep their places with noreorder:.
        _ = q("noreorder: report-00")
        let firstBefore = h.results.first.map(h.name)
        fm.createFile(atPath: tree.appendingPathComponent("Documents/report-000.txt").path, contents: Data("n".utf8))
        wait(5) { h.results.count == 10 }
        check(h.results.count == 10 && h.results.last.map(h.name) == "report-000.txt" && h.results.first.map(h.name) == firstBefore,
              "file search: noreorder: new matches join at the end, rows stay where they were")
        try? fm.removeItem(at: tree.appendingPathComponent("Documents/report-000.txt"))

        // The journal: Put Back an outside rename, delete entries, statistics.
        let before = docs.appendingPathComponent("tasks.txt"), after = docs.appendingPathComponent("tasks renamed.txt")
        try? fm.moveItem(at: before, to: after)
        wait(5) { tool.journal.entries.contains { $0.action == .renamed && $0.path == before.path } }
        let entry = tool.journal.entries.last { $0.action == .renamed && $0.path == before.path }
        check(entry?.newPath == after.path, "file search: the journal pairs an outside rename")
        System.resetRecorded()
        System.stubAnswers["search.journal.put-back"] = 0
        let back = entry.map { tool.putBack([$0]) } ?? 0
        check(back == 1 && System.didRecord("ask search.journal.put-back") && fm.fileExists(atPath: before.path) && !fm.fileExists(atPath: after.path),
              "file search: Put Back asks, then takes an outside rename back")
        System.stubAnswers["search.journal.put-back"] = 1
        if let e = entry { try? fm.moveItem(at: before, to: after); check(tool.putBack([e]) == 0 && fm.fileExists(atPath: after.path), "file search: Put Back does nothing when cancelled"); try? fm.moveItem(at: after, to: before) }
        System.stubAnswers["search.journal.put-back"] = nil
        let stats = tool.journal.statistics()
        check(stats.total == tool.journal.entries.count && stats.total > 0 && !stats.folders.isEmpty, "file search: journal statistics count the changes")
        let ids = Set(tool.journal.entries.prefix(2).map(\.id))
        System.stubAnswers["search.journal.delete"] = 1
        tool.deleteJournalEntries(ids)
        check(tool.journal.entries.contains { ids.contains($0.id) }, "file search: deleting journal entries asks first (cancel keeps them)")
        System.stubAnswers["search.journal.delete"] = 0
        tool.deleteJournalEntries(ids)
        check(!tool.journal.entries.contains { ids.contains($0.id) } && System.didRecord("ask search.journal.delete"), "file search: journal entries can be deleted")
        System.stubAnswers["search.journal.delete"] = nil

        // Bookmark folders: the Bookmarks menu, Open All.
        var lib = tool.library
        var a = SearchBookmark(name: "Reports", search: "report"); a.group = "Work"
        var b = SearchBookmark(name: "Songs", search: "song"); b.group = "Work"
        lib.bookmarks += [SearchBookmark(name: "Notes", search: "notes"), a, b]
        tool.saveLibrary(lib)
        let menu = NSMenu()
        BookmarksMenu.fill(menu, tool: tool, front: { nil })
        let work = menu.items.first { $0.title == "Work" }
        check(menu.items.contains { $0.title == "Notes" } && work?.submenu?.items.map(\.title).prefix(2) == ["Reports", "Songs"]
              && menu.items.last?.title == L("Open All Bookmarks"), "file search: the Bookmarks menu shows folders as submenus")
        System.resetRecorded()
        (work?.submenu?.items.last as? ClosureMenuItem)?.fire()
        check(System.didRecord("open bookmarks 2"), "file search: Open All in Tabs opens a folder's bookmarks")
        check(tool.library.bookmarkFolders == ["Work"] && tool.library.folderNameProblem("work") == .taken, "file search: bookmark folder names are unique")
        var cleaned = tool.library
        cleaned.deleteBookmarkFolder("Work"); cleaned.bookmarks.removeAll { $0.name == "Notes" }
        tool.saveLibrary(cleaned)

        // The property index: gathered in the background, used by searches, off forgets it.
        tool.update {
            $0.propertyIndex.on = true; $0.propertyIndex.properties = ["wordcount"]
            $0.propertyIndex.includeFolders = [tree.appendingPathComponent("Work").path]; $0.propertyIndex.content = true
        }
        wait(15) { !tool.gatherer.running }
        check(tool.properties.store === tool.gatherer.store && tool.gatherer.store.count >= 4 && tool.gatherer.store.contentCount >= 4,
              "file search: the property index remembers chosen properties and text (\(tool.gatherer.store.count), \(tool.gatherer.store.contentCount))")
        check(q("wordcount:1 alpha").count == 2 && fm.fileExists(atPath: tool.gatherer.valuesURL?.path ?? "/none"),
              "file search: searches use remembered values; they are saved")
        let alpha = tree.appendingPathComponent("Work/alpha.txt").path
        if let e = DirectoryReader.entry(alpha) {
            tool.gatherer.store.rememberText(alpha, size: e.size, modified: Double(e.modified), text: "remembered marker")
            check(q("content:\"remembered marker\"") == ["alpha.txt"], "file search: content: answers from remembered text")
        }
        tool.gatherer.start()
        check(tool.gatherer.line != nil || !tool.gatherer.running, "file search: gathering shows progress in the status bar")
        tool.gatherer.setPaused(true)
        check(!tool.gatherer.running || tool.gatherer.paused, "file search: gathering can be paused")
        tool.gatherer.setPaused(false)
        wait(15) { !tool.gatherer.running }
        tool.update { $0.propertyIndex = PropertyIndexSettings() }
        check(tool.properties.store == nil && tool.gatherer.store.count == 0 && !fm.fileExists(atPath: tool.gatherer.valuesURL?.path ?? "/none"),
              "file search: switching the property index off forgets it")
        try? fm.removeItem(at: docs); try? fm.removeItem(at: trash)
    }
}
