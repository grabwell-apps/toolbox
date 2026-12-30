import AppKit
import SwiftUI
import ToolboxCore

extension Snapshot {
    /// The Window Zones windows, drawn off screen: the layout editor (laptop and smallest size), its dialogs, the
    /// palette and the zone editors (grid and canvas, with their hint window).
    static func zoneSnapshots(_ tool: ZonesTool, save: (AnyView, String, CGFloat, CGFloat?) -> Void, nsview: (NSView, String) -> Void) {
        tool.refreshDisplays()
        tool.changeLibrary {
            let g = $0.create(name: "Coding", type: .grid, id: "snap.grid")
            var gl = g; gl.zones = [UnitRect(0, 0, 0.5, 1), UnitRect(0.5, 0, 0.5, 0.5), UnitRect(0.5, 0.5, 0.5, 0.5)]
            $0.update(gl)
            try? $0.setQuickKey(1, for: g.id)
            var cl = $0.create(name: "Writing", type: .canvas, id: "snap.canvas")
            cl.zones = [UnitRect(0.05, 0.05, 0.5, 0.8), UnitRect(0.45, 0.3, 0.5, 0.6)]
            $0.update(cl)
        }
        let ed = tool.editor
        save(AnyView(LayoutEditorView(editor: ed, tool: tool)), "zones-editor-laptop", 820, 700)
        save(AnyView(LayoutEditorView(editor: ed, tool: tool)), "zones-editor-min", 360, 420)
        if let t = tool.library.layout(TemplateKind.priorityGrid.layoutID) {
            save(AnyView(TemplateDialog(editor: ed, tool: tool, layout: t)), "zones-dialog-template", 480, nil)
        }
        if let g = tool.library.layout("snap.grid") {
            save(AnyView(CustomDialog(editor: ed, tool: tool, layout: g)), "zones-dialog-custom", 480, nil)
            save(AnyView(CustomDialog(editor: ed, tool: tool, layout: g)), "zones-dialog-custom-min", 340, nil)
        }
        save(AnyView(NewLayoutDialog(editor: ed, name: tool.library.nextCustomName())), "zones-dialog-new", 420, nil)
        save(AnyView(PaletteView(controller: tool.palette, size: CGFloat(tool.settings.paletteSize)).fixedSize()), "zones-palette", 420, nil)
        for (id, name) in [("snap.grid", "zones-zone-editor-grid"), ("snap.canvas", "zones-zone-editor-canvas")] {
            guard let l = tool.library.layout(id) else { continue }
            let v = ZoneEditView(frame: CGRect(x: 0, y: 0, width: 1440, height: 875))
            v.layout = l
            v.palette = ZonePalette(tool.settings, dark: false)
            nsview(v, name)
            save(AnyView(ZoneEditorHints(view: v).frame(width: 360)), name + "-hints", 360, nil)
        }
    }
}
