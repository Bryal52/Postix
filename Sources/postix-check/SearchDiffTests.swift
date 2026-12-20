import Foundation
import PostixCore

extension Tests {
    static func searchDiffTests() {
        // MARK: ⌘K search
        var spec = RequestSpec()
        spec.method = "POST"; spec.url = "{{base}}/v1/card2card/transfer"
        spec.headers = [KV("X-Idempotency-Key", "{{uuid}}")]
        spec.body.mode = .raw; spec.body.raw = #"{"amount": 100000, "currency": "UZS"}"#
        let transfer = SavedRequest(name: "Transfer money", spec: spec, scripts: Scripts(post: "pm.test('ok', () => pm.response.to.have.status(200))"))
        var s2 = RequestSpec(); s2.url = "{{base}}/v1/balance"
        let balance = SavedRequest(name: "Balance", spec: s2)
        let folder = Folder(name: "Payments", items: [.request(transfer)])
        let bank = RequestCollection(name: "Bank", items: [.folder(folder), .request(balance)])
        var ws = Workspace()
        ws.collections = [bank]
        ws.environments = [RequestEnvironment(name: "Dev", values: [EnvVariable("cardToken", "SECRET-CARD-777", type: .secret)])]
        ws.flows = [Flow(name: "Pay flow")]
        var ex = Execution()
        ex.response = HTTPResponse(status: 200, headers: [], body: Data(#"{"status":"approved","rrn":"ABC123456"}"#.utf8), durationMs: 12)
        let h = HistoryItem(name: "Transfer money", spec: spec, scripts: Scripts(), execution: ex)

        func run(_ q: String) -> Search.Result { Search.run(q, workspace: ws, history: [h]) }
        check(run("").isEmpty && run("   ").isEmpty, "search: empty query finds nothing")
        let byName = run("transfer")
        check(byName.hits.first?.section == .requests && byName.hits.first?.title == "Transfer money" && byName.hits.first?.subtitle == "Bank / Payments",
              "search: request by name first, with its path: \(byName.hits.map(\.title))")
        check(byName.hits.filter { $0.section == .requests }.count == 1, "search: one hit per request even when name and URL match")
        check(run("CARD2CARD").hits.first.map { $0.field == "URL" && $0.method == "POST" } == true, "search: case-insensitive URL match")
        check(run("idempotency").hits.first?.field == "Header", "search: header names")
        check(run("currency").hits.first.map { $0.field == "Body" && ($0.snippet ?? "").contains("UZS") } == true, "search: request body with a snippet")
        check(run("to.have.status").hits.first?.field == "Script", "search: scripts")
        check(run("payments").hits.contains { $0.target == .folder(collectionId: bank.id, folderId: folder.id) }, "search: folders")
        check(run("cardToken").hits.contains { $0.section == .environments && $0.target == .environment(ws.environments[0].id) },
              "search: environment variable names")
        check(run("SECRET-CARD").isEmpty, "search: never variable values")
        check(run("pay flow").hits.contains { $0.section == .flows }, "search: flows")
        let resp = run("ABC123456").hits
        check(resp.count == 1 && resp[0].section == .responses && resp[0].target == .history(h.id), "search: response bodies in history")
        let sec = run("a").hits.map(\.section)
        check(sec == sec.sorted(), "search: grouped in section order")
        // Snippet: the match is marked inside a one-line excerpt.
        let long = String(repeating: "x", count: 200) + "\nneedle\n" + String(repeating: "y", count: 200)
        let (snip, r) = Search.snippet(long, long.range(of: "needle")!)
        check((snip as NSString).substring(with: r) == "needle" && snip.hasPrefix("…") && snip.hasSuffix("…") && !snip.contains("\n") && snip.count < 110,
              "search: snippet around the match: \(snip)")
        // Many requests: capped per section, total kept.
        var many = Workspace()
        many.collections = [RequestCollection(name: "Big", items: (1...200).map { .request(SavedRequest(name: "Item \($0)", spec: RequestSpec())) })]
        let m = Search.run("item", workspace: many, history: [])
        check(m.hits.count == Search.perSection && m.totals[.requests] == 200, "search: \(Search.perSection) per section, total counted")
        let t0 = Date()
        var huge = Workspace()
        huge.collections = (1...30).map { c in RequestCollection(name: "C\(c)", items: (1...400).map { i in
            var sp = RequestSpec(); sp.url = "https://api.example/v\(c)/items/\(i)"; sp.body.mode = .raw; sp.body.raw = String(repeating: "{\"k\":\(i)}", count: 50)
            return .request(SavedRequest(name: "Request \(c)-\(i)", spec: sp)) }) }
        let hist = (1...2000).map { i -> HistoryItem in
            var e = Execution(); e.response = HTTPResponse(status: 200, headers: [], body: Data(String(repeating: "{\"id\":\(i)}", count: 200).utf8), durationMs: 1)
            return HistoryItem(name: "H\(i)", spec: RequestSpec(), scripts: Scripts(), execution: e) }
        _ = Search.run("zzz-not-there", workspace: huge, history: hist)
        let ms = Date().timeIntervalSince(t0) * 1000
        print("  search over 12 000 requests + 2000 history bodies: \(Int(ms)) ms")
        check(ms < 1500, "search: big workspace searched quickly (\(Int(ms)) ms)")
        var calls = 0
        check(Search.run("item", workspace: huge, history: hist, cancelled: { calls += 1; return calls > 3 }).isEmpty, "search: can be cancelled")

        // MARK: Response diff
        func mk(_ status: Int, _ body: String, _ headers: [Header] = []) -> HTTPResponse {
            HTTPResponse(status: status, headers: headers, body: Data(body.utf8), durationMs: 1)
        }
        let a = mk(200, #"{"id":1,"status":"pending","items":[{"amount":100},{"amount":200}],"meta":{"page":1},"flag":true,"note":null}"#,
                     [Header("Content-Type", "application/json"), Header("Date", "Mon"), Header("X-Version", "1")])
        let b = mk(201, #"{"id":1,"status":"approved","items":[{"amount":100},{"amount":250},{"amount":5}],"meta":{},"flag":1,"note":null,"new":"x"}"#,
                     [Header("content-type", "application/json"), Header("Date", "Tue"), Header("X-Version", "2"), Header("X-New", "y")])
        let d = ResponseDiff.compare(old: a, new: b)
        check(d.status?.old == 200 && d.status?.new == 201, "diff: status change")
        check(d.headers.map(\.path) == ["X-New", "X-Version"] && d.headers[1].old == "1" && d.headers[1].new == "2",
              "diff: headers compared case-insensitively, Date left out: \(d.headers.map(\.path))")
        check(ResponseDiff.compare(old: a, new: b, allHeaders: true).headers.contains { $0.path == "Date" }, "diff: all headers when asked")
        let f = Dictionary(uniqueKeysWithValues: (d.fields ?? []).map { ($0.path, $0) })
        check(f["$.status"]?.kind == .changed && f["$.status"]?.old == "\"pending\"" && f["$.status"]?.new == "\"approved\"", "diff: changed field with old and new")
        check(f["$.items[1].amount"]?.new == "250" && f["$.items[2]"]?.kind == .added, "diff: array items by index")
        check(f["$.meta.page"]?.kind == .removed && f["$.new"]?.kind == .added, "diff: removed and added keys")
        check(f["$.flag"]?.old == "true" && f["$.flag"]?.new == "1", "diff: true and 1 are different")
        check(f["$.id"] == nil && f["$.note"] == nil && f["$.items[0].amount"] == nil, "diff: equal fields not listed")
        check(ResponseDiff.json(["a b": 1, "2x": 1], ["a b": 2, "2x": 2]).map(\.path) == [#"$["2x"]"#, #"$["a b"]"#], "diff: odd keys bracketed")
        check(d.lines.contains { $0.op == .removed && $0.text.contains("pending") } && d.lines.contains { $0.op == .added && $0.text.contains("approved") },
              "diff: pretty JSON lines")
        let same = ResponseDiff.compare(old: a, new: mk(200, #"{"note":null,"flag":true,"meta":{"page":1},"items":[{"amount":100},{"amount":200}],"status":"pending","id":1}"#,
                                                          [Header("Content-Type", "application/json"), Header("Date", "Wed"), Header("X-Version", "1")]))
        check(same.identical, "diff: key order and Date don't matter")
        let t = ResponseDiff.compare(old: mk(200, "one\ntwo\nthree"), new: mk(200, "one\n2\nthree\nfour"))
        check(t.fields == nil && t.lines.map(\.op) == [.same, .removed, .added, .same, .added], "diff: text by lines: \(t.lines.map(\.op))")
        check(t.lines.last?.newNumber == 4 && t.lines[1].oldNumber == 2, "diff: line numbers on both sides")
        let x = ResponseDiff.compare(old: mk(200, "<a><b>1</b></a>"), new: mk(200, "<a><b>2</b></a>"))
        check(x.lines.contains { $0.op == .added && $0.text.contains("<b>2</b>") }, "diff: XML pretty-printed before comparing")
        check(ResponseDiff.compare(old: mk(204, ""), new: mk(204, "")).identical, "diff: two empty bodies")
        let big1 = (1...30_000).map { "line \($0)" }.joined(separator: "\n")
        let t1 = Date()
        let bd = ResponseDiff.compare(old: mk(200, big1), new: mk(200, big1 + "\nmore"))
        check(bd.linesTooLarge && !bd.identical && Date().timeIntervalSince(t1) < 2, "diff: huge text is not compared line by line")
        let mid1 = (1...5000).map { "{\"n\": \($0)}" }.joined(separator: "\n")
        let t2 = Date()
        _ = ResponseDiff.compare(old: mk(200, mid1), new: mk(200, mid1.replacingOccurrences(of: "\"n\": 2500}", with: "\"n\": -1}")))
        let dms = Date().timeIntervalSince(t2) * 1000
        print("  diff of two 5000-line bodies: \(Int(dms)) ms")
        check(dms < 1000, "diff: 5000 lines quickly (\(Int(dms)) ms)")
    }
}
