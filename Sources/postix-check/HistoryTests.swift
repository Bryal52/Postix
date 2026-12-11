import Foundation
import PostixCore

extension Tests {
    /// History of sent requests and Set-Cookie parsing.
    static func historyTests() {
        // Export: one folder per day, newest first, request names with the time
        do {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
            func item(_ name: String, _ t: TimeInterval) -> HistoryItem {
                var ex = Execution(); ex.date = Date(timeIntervalSince1970: t)
                return HistoryItem(name: name, spec: (try? RequestSpec(curl: "curl https://x.io/\(name) -H 'A: 1'")) ?? RequestSpec(), scripts: Scripts(post: "pm.test('x', ()=>{})"), execution: ex)
            }
            let c = HistoryStore.collection([item("a", 0), item("b", 3600), item("c", 86_400 + 60)], calendar: cal)
            let folders = c.items.compactMap { if case .folder(let f) = $0 { return f } else { return nil } }
            expect(folders.map(\.name) == ["1970-01-02", "1970-01-01"], "history export folders by day: \(folders.map(\.name))")
            let names = folders.last?.items.compactMap { if case .request(let r) = $0 { return r.name } else { return nil } }
            expect(names == ["01:00:00 b", "00:00:00 a"], "history export names: \(names ?? [])")
            let back = (try? c.postmanJSON()).flatMap { try? RequestCollection(postman: $0) }
            expect(back?.items.count == 2, "history export is a Postman collection")
        }
        // Only the newest bodies are kept
        do {
            var ex = Execution()
            ex.response = HTTPResponse(status: 201, headers: [Header("A", "1")], body: Data("body".utf8), durationMs: 1)
            ex.sent = .init(method: "POST", url: "https://x.io", headers: [], body: Data("sent".utf8))
            let many = (0..<(HistoryStore.fullBodies + 5)).map { HistoryItem(name: "r\($0)", spec: RequestSpec(), scripts: Scripts(), execution: ex) }
            let slim = HistoryStore.slimmed(many)
            let last = slim.last!.execution
            expect(slim.first?.execution.response?.body == Data("body".utf8), "newest keep bodies")
            expect(last.response?.body.isEmpty == true && last.sent?.body == nil && last.response?.status == 201 && last.note != nil, "old items lose bodies only")
            expect(slim.count == many.count && slim[HistoryStore.fullBodies - 1].execution.note == nil, "slimming keeps every item")
        }
        // Copy texts
        do {
            var b = RequestBody(); b.mode = .urlencoded; b.urlencoded = [KV("a", "1"), KV("b", "2", enabled: false)]
            expect(CopyText.body(b) == "a=1", "copy urlencoded body")
            expect(CopyText.pairs([KV("X", "1"), KV("", "z"), KV("Y", "2")]) == "X: 1\nY: 2", "copy headers rows")
            expect(CopyText.tests([TestResult(name: "ok", passed: true), TestResult(name: "no", passed: false, error: "boom")]) == "PASS ok\nFAIL no — boom", "copy tests")
        }
        // 1. Big bodies are cut to 64 KB, the flag says so
        var ex = Execution()
        ex.response = HTTPResponse(status: 200, headers: [], body: Data(repeating: 65, count: 200_000), durationMs: 5)
        ex.sent = .init(method: "POST", url: "https://x.test", headers: [], body: Data(repeating: 66, count: 100_000))
        let item = HistoryItem(name: "Big", spec: RequestSpec(), scripts: Scripts(), execution: ex)
        expect(item.execution.response?.body.count == HistoryItem.bodyLimit && item.truncated, "response body cut")
        expect(item.execution.sent?.body?.count == HistoryItem.bodyLimit, "sent body cut")
        let small = HistoryItem(name: "Small", spec: RequestSpec(), scripts: Scripts(), execution: Execution())
        expect(!small.truncated, "small not truncated")

        // 2. Store: newest first, limit, save → load
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-hist-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(file: dir.appendingPathComponent("history.json"), limit: 3)
        var items: [HistoryItem] = []
        for i in 0..<5 {
            var e = Execution(); e.date = Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 3600)
            items = HistoryStore.adding(HistoryItem(name: "R\(i)", spec: RequestSpec(), scripts: Scripts(), execution: e), to: items, limit: 3)
        }
        expect(items.map(\.name) == ["R4", "R3", "R2"], "newest first, limited: \(items.map(\.name))")
        do { try store.save(items) } catch { expect(false, "history save: \(error)") }
        expect(store.load().map(\.name) == ["R4", "R3", "R2"], "history loaded")
        expect(HistoryStore(file: dir.appendingPathComponent("missing.json")).load().isEmpty, "no file → empty")

        // 3. By day
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        func at(_ day: Int, _ hour: Int) -> HistoryItem {
            var e = Execution(); e.date = cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
            return HistoryItem(name: "\(day)-\(hour)", spec: RequestSpec(), scripts: Scripts(), execution: e)
        }
        let days = HistoryStore.days([at(20, 15), at(20, 9), at(19, 23)], calendar: cal)
        expect(days.count == 2 && days[0].items.map(\.name) == ["20-15", "20-9"] && days[1].items.count == 1, "grouped by day")

        // 4. Cookies
        let url = URL(string: "https://api.example.com/login")!
        let c = Cookie.parse(setCookie: "sid=abc123; Path=/; Domain=.example.com; Expires=Wed, 21 Oct 2026 07:28:00 GMT; HttpOnly; Secure", url: url)
        expect(c?.name == "sid" && c?.value == "abc123" && c?.domain == ".example.com" && c?.path == "/", "cookie fields: \(String(describing: c))")
        expect(c?.httpOnly == true && c?.secure == true && c?.expires != nil, "cookie flags")
        let d = Cookie.parse(setCookie: "theme=dark", url: url)
        expect(d?.domain == "api.example.com" && d?.path == "/" && d?.httpOnly == false && d?.expires == nil, "defaults from URL")
        let m = Cookie.parse(setCookie: "a=1; Max-Age=60", url: url)
        expect(m?.expires != nil, "max-age")
        expect(Cookie.parse(setCookie: "garbage", url: url) == nil && Cookie.parse(setCookie: "=x", url: url) == nil, "garbage")
        let all = Cookie.from(headers: [Header("Set-Cookie", "a=1"), Header("content-type", "x"), Header("set-cookie", "b=2")], url: url)
        expect(all.map(\.name) == ["a", "b"], "from headers")
    }
}

extension Tests {
    /// The log file: line format, levels, rotation, nothing written when not configured.
    static func logTests() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = LogFile(directory: dir, maxBytes: 300, keep: 2)
        log.write(.info, "http", "POST https://api.test/pay → 200 (42 ms, 71 B)")
        log.write(.error, "store", "Could not save: disk full")
        log.flush()
        let text = (try? String(contentsOf: log.current, encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n")
        expect(lines.count == 2, "two lines: \(lines)")
        expect(lines.first?.contains("[INFO] [http] POST https://api.test/pay → 200") == true, "line format: \(lines.first ?? "")")
        expect(lines.last?.contains("[ERROR] [store]") == true, "error level")
        expect(lines.first.map { ISO8601DateFormatter.withFraction.date(from: String($0.prefix { $0 != " " })) != nil } == true,
               "line starts with an ISO 8601 time")
        // Rotation: postix.log → postix.1.log → postix.2.log, older ones dropped
        for i in 0..<40 { log.write(.info, "test", "line \(i) " + String(repeating: "x", count: 40)) }
        log.flush()
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        expect(files == ["postix.1.log", "postix.2.log", "postix.log"], "rotated files: \(files)")
        let size = (try? FileManager.default.attributesOfItem(atPath: log.current.path)[.size] as? Int) ?? 0
        expect(size <= 300, "current file stays small: \(size)")
        // Line breaks inside a message don't break the format
        log.write(.info, "test", "a\nb")
        log.flush()
        expect((try? String(contentsOf: log.current, encoding: .utf8))?.contains("a\\nb") == true, "newlines escaped")
        // Not configured: the shared log writes nothing anywhere
        expect(Log.file == nil, "no file log unless the app turns it on")
    }
}
