import CryptoKit
import Foundation
import PostixCore

extension Tests {
    /// Saves skip unchanged files without re-encoding them; every real change must still reach the disk.
    static func saveCacheTests() {
        for sealed in [false, true] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-savecache-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let key = SymmetricKey(size: .bits256)
            let store = WorkspaceStore(directory: dir, vault: nil, fileKey: key, seal: sealed)
            var ws = Workspace()
            var spec = RequestSpec(); spec.url = "https://a.test/1"
            let req = SavedRequest(name: "One", spec: spec)
            ws.collections = [RequestCollection(name: "A", items: [.request(req)]), RequestCollection(name: "B")]
            try? store.save(ws)
            try? store.save(ws)   // unchanged: skipped
            ws.collections[0].update(req.id) { item in
                guard case .request(var r) = item else { return }
                r.spec.url = "https://a.test/changed"
                item = .request(r)
            }
            try? store.save(ws)
            ws.collections[1].name = "B renamed"
            try? store.save(ws)
            let fresh = WorkspaceStore(directory: dir, vault: nil, fileKey: key, seal: sealed)
            var (back, problems) = fresh.load()
            let url: String? = { if case .request(let r)? = back.collections.first?.items.first { return r.spec.url }; return nil }()
            check(problems.isEmpty && url == "https://a.test/changed" && back.collections.map(\.name) == ["A", "B renamed"],
                  "save cache: changes after skipped saves reach the disk (sealed \(sealed))")
            // A store that just loaded skips unchanged files on its first save, and still writes a change.
            back.collections[0].name = "A2"
            try? fresh.save(back)
            let (third, _) = WorkspaceStore(directory: dir, vault: nil, fileKey: key, seal: sealed).load()
            check(third.collections.map(\.name) == ["A2", "B renamed"], "save cache: first save after load writes the change (sealed \(sealed))")
            // A file removed behind the store's back is written again even though the value didn't change.
            let files = (try? FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent("collections"), includingPropertiesForKeys: nil)) ?? []
            if let f = files.first { try? FileManager.default.removeItem(at: f) }
            try? fresh.save(back)
            check(WorkspaceStore(directory: dir, vault: nil, fileKey: key, seal: sealed).load().0.collections.count == 2, "save cache: a deleted file is rewritten (sealed \(sealed))")
        }
    }
}
