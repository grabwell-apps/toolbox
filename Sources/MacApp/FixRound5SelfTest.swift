import AppKit
import ToolboxCore

/// Fix round 5 (Sidedesk run 3, BUG 34-37): the app-side checks. Everything runs on stubs; nothing leaves the process.
extension SelfTest {
    static func fixRound5Checks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered) {
        // BUG 36: the command line waits for the app's answer and shows it, with the app's exit code.
        System.resetRecorded()
        System.stubRunReply = (1, "“/Volumes/NotIndexed” isn't in an indexed place.")
        let failed = CLIRunner.send(tool: "search", action: "rescan", arguments: ["/Volumes/NotIndexed"])
        check(failed.code == 1 && failed.output.contains("isn't in an indexed place"), "command line (BUG 36): an error from the app is printed with a non-zero exit (\(failed.code) \(failed.output))")
        check(System.recorded.contains { $0.contains("://run/search/rescan?") && $0.contains(RunReply.parameter + "=") }, "command line (BUG 36): the link carries a reply token")
        System.stubRunReply = (0, "")
        check(CLIRunner.send(tool: "search", action: "open", arguments: []).output == Lf(L("Done in %@."), AppInfo.name), "command line: an empty answer says it was done")
        System.stubRunReply = nil
        let old = CLIRunner.send(tool: "search", action: "open", arguments: [])
        check(old.code == 0 && old.output == Lf(L("Sent to %@."), AppInfo.name), "command line: no answer (an older app) still says it was sent")

        // The app side: a link with a token answers it instead of showing a notification.
        System.resetRecorded()
        c.handleURL(URL(string: "\(AppInfo.scheme)://run/nosuchtool/open?\(RunReply.parameter)=T1")!)
        check(System.recorded.contains { $0.hasPrefix("reply 1 ") && $0.contains("nosuchtool") } && !System.didRecord("notify"),
              "links (BUG 36): an error goes back to the command line, not to a notification (\(System.recorded))")
        System.resetRecorded()
        c.handleURL(URL(string: "\(AppInfo.scheme)://run/nosuchtool/open")!)
        check(!System.recorded.contains { $0.hasPrefix("reply") }, "links: a link without a token gets no reply")
        if model.isActive(ToolCatalog.find("search")!) {
            System.resetRecorded()
            c.handleURL(URL(string: "\(AppInfo.scheme)://run/search/rescan?arg00=/Volumes/NotIndexedSelfTest&\(RunReply.parameter)=T2")!)
            check(System.recorded.contains { $0.hasPrefix("reply 1 ") && $0.contains("/Volumes/NotIndexedSelfTest") },
                  "search (BUG 36): rescan outside the indexed places answers with the reason (\(System.recorded.filter { $0.hasPrefix("reply") }))")
        }

        // BUG 37: sensors in natural order.
        let raw = ["CPU die 10", "CPU die 1 #2", "CPU die 2", "CPU die 1", "CPU die 10 #2"].map { SensorReading(id: $0, name: $0, kind: .temperature, value: 40) }
        let shown = SensorLayout().apply(raw).map(\.name)
        check(shown == ["CPU die 1", "CPU die 1 #2", "CPU die 2", "CPU die 10", "CPU die 10 #2"], "sensors (BUG 37): numbers in names sort as numbers (\(shown))")
        System.resetRecorded()
    }
}
