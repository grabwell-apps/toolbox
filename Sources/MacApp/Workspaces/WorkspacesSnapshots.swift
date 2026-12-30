import AppKit
import SwiftUI
import ToolboxCore

extension Snapshot {
    /// The Workspaces windows, drawn off screen: the editor (overview and edit page, laptop and smallest size), the
    /// capture panel, the launch status window, Display Setups, the stored windows list, the link chooser and the
    /// profile chooser. Windows and displays are stand-ins; nothing is launched.
    static func workspaceSnapshots(_ tool: WorkspacesTool, save: (AnyView, String, CGFloat, CGFloat?) -> Void) {
        let main = System.stubDisplays[0]
        let side = DisplayInfo(key: "snap-side", number: 2, name: "Studio Display", frame: CGRect(x: 1440, y: -200, width: 2560, height: 1440),
                               visibleFrame: CGRect(x: 1440, y: -175, width: 2560, height: 1415), scale: 2)
        func win(_ app: String, _ id: String, _ title: String, _ d: DisplayInfo, _ r: CGRect, order: Int) -> SavedWindow {
            SavedWindow(bundleID: id, appName: app, title: title, displayKey: d.key, frame: r, order: order)
        }
        let windows = [
            win("Notes", "snap.notes", "Ideas", main, CGRect(x: 0, y: 25, width: 720, height: 875), order: 0),
            win("Browser", "snap.browser", "Project board", main, CGRect(x: 720, y: 25, width: 720, height: 875), order: 1),
            win("Terminal", "snap.terminal", "build", side, CGRect(x: 1440, y: -175, width: 1280, height: 700), order: 2),
            win("Mail", "snap.mail", "Inbox", side, CGRect(x: 2720, y: -175, width: 1280, height: 1415), order: 3),
        ]
        var coding = Workspace(id: "snap.coding", name: "Coding", sets: [WindowSet(displays: [main, side], windows: windows)])
        coding.lastLaunched = Date().addingTimeInterval(-3 * 3600)
        coding.sets[0].windows[1].openItem = "https://example.com/board"
        let writing = Workspace(id: "snap.writing", name: "Writing", sets: [WindowSet(displays: [main], windows: Array(windows.prefix(2)))])
        let laptopOnly = Workspace(id: "snap.calls", name: "Calls and chat", sets: [WindowSet(displays: [main], windows: [windows[3]])])
        System.stubDisplays = [main, side]
        tool.refreshDisplays()
        tool.change { lib in
            for w in [coding, writing, laptopOnly] { lib.save(w) }
            let i = lib.ensureConfiguration(for: [main, side])
            _ = lib.configurations[i].storeAll(windows, replace: true)
            lib.configurations[i].profiles.append(WindowProfile(name: "Presenting", windows: [windows[0]]))
            var script = SetupAction(name: "Turn on Do Not Disturb", kind: .shortcut, text: "Focus On")
            script.onlyOnDisplayChange = false
            lib.configurations[i].actions = [script, SetupAction(name: "Dock to the left", kind: .shell, text: "defaults write com.apple.dock orientation left")]
            _ = lib.ensureConfiguration(for: [main])
        }

        // Editor: overview and edit page.
        let ed = tool.editor
        save(AnyView(WorkspacesEditorView(editor: ed, tool: tool)), "workspaces-editor-laptop", 1100, 760)
        save(AnyView(WorkspacesEditorView(editor: ed, tool: tool)), "workspaces-editor-min", 750, 680)
        ed.begin(coding, isNew: false)
        ed.expanded = [windows[1].id]
        save(AnyView(WorkspacesEditorView(editor: ed, tool: tool)), "workspaces-edit-laptop", 1100, 760)
        save(AnyView(WorkspacesEditorView(editor: ed, tool: tool)), "workspaces-edit-min", 750, 680)
        // A saved display that isn't connected now.
        System.stubDisplays = [main]
        tool.refreshDisplays()
        ed.begin(coding, isNew: false)
        ed.missingDisplay = true
        save(AnyView(WorkspacesEditorView(editor: ed, tool: tool)), "workspaces-edit-missing-display", 1100, 760)
        ed.draft = nil
        ed.missingDisplay = false
        System.stubDisplays = [main, side]
        tool.refreshDisplays()

        save(AnyView(CapturePanelView(capture: tool.capture)), "workspaces-capture-panel", CaptureController.panelSize.width, CaptureController.panelSize.height - 28)

        // Launch status: one placed, one not installed, one started without a window, one waiting.
        let open = FakeWindow(key: "s1", app: "Notes", bundleID: "snap.notes", title: "Ideas", frame: CGRect(x: 30, y: 60, width: 500, height: 400))
        System.stubWindows = [open]
        System.stubMissingApps = ["snap.terminal"]
        System.stubRunning = [("snap.browser", "Browser"), ("snap.mail", "Mail")]
        tool.update { $0.closeStatusWhenDone = false }
        let session = LaunchSession(tool: tool, workspace: coding, set: coding.sets[0], timeout: nil, activeDisplay: nil)
        tool.session = session
        session.start()
        save(AnyView(LaunchStatusView(session: session, dismiss: {})), "workspaces-launch-status", LaunchStatusWindow.size.width, LaunchStatusWindow.size.height)
        System.stubWindows = []; System.stubMissingApps = []; System.stubRunning = []
        tool.session = nil

        // Display Setups, stored windows, link and profile choosers.
        let setups = tool.setups
        setups.selected = tool.currentConfiguration?.id
        save(AnyView(DisplaySetupsView(c: setups, tool: tool)), "workspaces-setups-laptop", DisplaySetupsController.size.width, DisplaySetupsController.size.height)
        save(AnyView(DisplaySetupsView(c: setups, tool: tool)), "workspaces-setups-min", DisplaySetupsController.minSize.width, DisplaySetupsController.minSize.height)
        if let id = tool.currentConfiguration?.id {
            save(AnyView(StoredWindowsView(tool: tool, setupID: id)), "workspaces-stored", 760, 460)
            save(AnyView(StoredWindowsView(tool: tool, setupID: id)), "workspaces-stored-min", 600, 360)
        }
        save(AnyView(LinkChooserView(tool: tool, title: "Quarterly report", bundleID: "snap.browser", appName: "Browser", close: {})), "workspaces-link", 520, 460)
        save(AnyView(LinkChooserView(tool: tool, title: "Quarterly report", bundleID: "snap.browser", appName: "Browser", close: {})), "workspaces-link-min", 420, 320)
        tool.chooser.advance()
        save(AnyView(ProfileChooserView(chooser: tool.chooser)), "workspaces-profile-chooser", ProfileChooser.size.width, ProfileChooser.size.height)
        tool.chooser.hide()
    }
}
