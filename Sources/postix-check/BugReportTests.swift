import Foundation
import PostixCore

extension Tests {
    static func bugReportTests() {
        let home = "/Users/someone"
        let line = #"2026-12-11T10:00:00Z INFO http POST https://pay.bank.example/v1/card2card?token=abc → 200 (312 ms), environment: Prod Bank, data in /Users/someone/Library/Application Support/Postix, "Payments to Ivan", mail ivan@bank.example"#
        let c = BugReport.clean(line, home: home)
        check(!c.contains("bank.example") && c.contains("https://‹host›/v1/card2card?‹query›"), "bug report: host and query hidden: \(c)")
        check(!c.contains("someone") && c.contains("~/Library"), "bug report: home folder hidden")
        check(!c.contains("Ivan") && c.contains("\"‹name›\""), "bug report: quoted names hidden")
        check(!c.contains("Prod Bank") && c.contains("environment: ‹name›"), "bug report: environment name hidden")
        check(!c.contains("ivan@"), "bug report: email hidden")
        check(BugReport.clean("environment: none)", home: home) == "environment: none)", "bug report: 'none' kept")

        let log = (1...500).map { "line \($0) GET https://h.example/p" }.joined(separator: "\n")
        let r = BugReport.build(description: "Send hangs\nwhen the body is big & has + signs", version: "1.1.0", system: "macOS 27.0.0 (Apple silicon)", log: log, home: home)
        check(r.title == "Send hangs", "bug report: title is the first line")
        check(r.body.contains("line 500") && !r.body.contains("line 300 ") && r.body.contains("last 200 lines"), "bug report: only the last 200 log lines")
        check(r.body.contains("Postix 1.1.0") && r.body.contains("macOS 27"), "bug report: versions")
        check(BugReport.build(description: "  ", version: "1", system: "s", log: "").title == "Bug report" &&
              !BugReport.build(description: "", version: "1", system: "s", log: "").body.contains("### Log"), "bug report: empty description and log")

        let url = BugReport.issueURL(r)
        check(url.absoluteString.count <= BugReport.maxURLLength, "bug report: link fits (\(url.absoluteString.count))")
        check(url.absoluteString.hasPrefix("https://github.com/Bryal52/Postix/issues/new?"), "bug report: GitHub new-issue link")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let body = items.first { $0.name == "body" }?.value ?? ""
        check(items.count == 3 && body.contains("big & has + signs") && body.contains("line 500") && !body.contains("line 301\n"),
              "bug report: body survives the link; oldest lines dropped first")
        check(url.absoluteString.contains("%2B") && !url.absoluteString.contains("+ signs"), "bug report: + encoded")
        let small = BugReport.build(description: "x", version: "1", system: "s", log: "one\ntwo")
        check(URLComponents(url: BugReport.issueURL(small), resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "body" }?.value == small.body,
              "bug report: a short report goes in whole")
        let huge = BugReport.build(description: String(repeating: "word ", count: 3000), version: "1", system: "s", log: log)
        check(BugReport.issueURL(huge).absoluteString.count <= BugReport.maxURLLength, "bug report: a very long description still fits")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-bug-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("postix.log")
        try? Data(((1...20000).map { "row \($0)" }.joined(separator: "\n") + "\n").utf8).write(to: f)
        let tail = BugReport.readLog(f, maxBytes: 1000)
        check(tail.hasSuffix("row 20000\n") && tail.hasPrefix("row ") && tail.utf8.count <= 1000, "bug report: reads only the end of a big log")
        try? FileManager.default.removeItem(at: dir)
    }
}
