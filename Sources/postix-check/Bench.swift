import Foundation
import PostixCore

enum Bench {
    static func time(_ name: String, _ f: () -> Void) {
        let t = Date(); f()
        print(String(format: "%-34@ %8.1f ms", name as NSString, Date().timeIntervalSince(t) * 1000))
    }

    static func json(_ bytes: Int) -> String {
        var parts: [String] = []
        var n = 0, size = 0
        while size < bytes {
            let p = #"{"id":\#(n),"name":"Item \#(n)","tags":["a","b","c"],"price":\#(n * 3).5,"nested":{"ok":true,"note":"some text here"}}"#
            parts.append(p); size += p.count; n += 1
        }
        return "[" + parts.joined(separator: ",") + "]"
    }

    static func run() {
        let body = Data(json(60_000).utf8)
        let items: [HistoryItem] = (0..<2000).map { i in
            var ex = Execution()
            ex.response = HTTPResponse(status: 200, headers: [Header("Content-Type", "application/json")], body: body, durationMs: 12)
            var spec = RequestSpec(); spec.url = "https://api.test/items/\(i)"; spec.body.mode = .raw; spec.body.raw = json(1_000)
            return HistoryItem(name: "Item \(i)", spec: spec, scripts: Scripts(), execution: ex)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-bench-\(UUID().uuidString)")
        let store = HistoryStore(file: dir.appendingPathComponent("history.json"))
        time("history save (2000 full items)") { try? store.save(items) }
        let slim = HistoryStore.slimmed(items)
        time("history save (slimmed)") { try? store.save(slim) }
        let size = (try? FileManager.default.attributesOfItem(atPath: store.file.path)[.size] as? Int) ?? 0
        print("history file size: \(size / 1_048_576) MB")
        var loaded: [HistoryItem] = []
        time("history load") { loaded = store.load() }
        print("loaded \(loaded.count)")
        let big = json(1_000_000)
        time("JSONFormat.pretty 1 MB") { _ = JSONFormat.pretty(big) }
        let mid = json(100_000)
        time("JSONFormat.pretty 100 KB") { _ = JSONFormat.pretty(mid) }
        let prettyMid = JSONFormat.pretty(mid), prettyBig = JSONFormat.pretty(big)
        time("Syntax.tokens JSON 100 KB") { _ = Syntax.tokens(prettyMid, .json) }
        time("Syntax.tokens JSON 1 MB") { _ = Syntax.tokens(prettyBig, .json) }
        time("Syntax.detect 1 MB") { _ = Syntax.detect(big) }
        let script = String(repeating: "pm.test('ok', () => { pm.expect(pm.response.code).to.eql(200); }); // check\n", count: 300)
        time("Syntax.tokens JS 25 KB") { _ = Syntax.tokens(script, .javascript) }
        try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
    }
}
