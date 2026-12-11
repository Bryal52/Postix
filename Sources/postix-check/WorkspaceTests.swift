import Foundation
import PostixCore

extension Tests {
    /// Collection tree editing and the workspace on disk.
    static func workspaceTests() {
        // A change deep inside a big file is saved even though the store remembers what it wrote
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-ws-\(UUID().uuidString)")
            let store = WorkspaceStore(directory: dir)
            var ws = Workspace()
            var c = RequestCollection(name: "Big")
            c.items = (0..<200).map { .request(SavedRequest(name: "r\($0)", spec: RequestSpec())) }
            ws.collections = [c]
            try? store.save(ws)
            ws.collections[0].items[199] = .request(SavedRequest(name: "changed", spec: RequestSpec()))
            try? store.save(ws)
            try? store.save(ws)
            let back = WorkspaceStore(directory: dir).load().0
            if case .request(let r)? = back.collections.first?.items.last { expect(r.name == "changed", "late change saved: \(r.name)") }
            else { expect(false, "late change saved") }
            try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
        }
        // 1. Tree operations
        let a = SavedRequest(name: "A", spec: RequestSpec())
        let b = SavedRequest(name: "B", spec: RequestSpec())
        let inner = Folder(name: "Inner", items: [.request(b)])
        let outer = Folder(name: "Outer", items: [.folder(inner)])
        var c = RequestCollection(name: "C", items: [.request(a), .folder(outer)])

        expect(c.item(b.id)?.name == "B", "find nested")
        expect(c.parent(of: b.id) == inner.id && c.parent(of: a.id) == nil, "parent")
        c.update(b.id) { item in if case .request(var r) = item { r.name = "B2"; item = .request(r) } }
        expect(c.item(b.id)?.name == "B2", "update nested")

        let n = SavedRequest(name: "N", spec: RequestSpec())
        c.insert(.request(n), into: inner.id, at: 0)
        expect(c.path(to: n.id)?.folders.map(\.name) == ["Outer", "Inner"], "insert into folder")
        expect(c.items.count == 2, "top level untouched")

        expect(c.move(a.id, into: inner.id, at: nil), "move request into folder")
        expect(c.items.map(\.name) == ["Outer"] && c.path(to: a.id)?.folders.last?.name == "Inner", "moved")
        expect(!c.move(outer.id, into: inner.id, at: nil), "folder can't go into its own child")
        expect(c.item(outer.id) != nil && c.items.count == 1, "nothing lost after refused move")
        expect(c.move(inner.id, into: nil, at: 0), "folder to top")
        expect(c.items.map(\.name) == ["Inner", "Outer"], "order at top: \(c.items.map(\.name))")

        guard let copyId = c.duplicate(inner.id), case .folder(let copy)? = c.item(copyId) else { expect(false, "duplicate"); return }
        expect(copy.name == "Inner Copy" && copy.items.count == 3, "copy has children")
        let ids = c.allRequests.map(\.id)
        expect(ids.count == 6 && Set(ids).count == 6 && copy.id != inner.id, "copied requests get new ids")
        expect(c.items.map(\.name) == ["Inner", "Inner Copy", "Outer"], "copy right after original")
        let removed = c.remove(copyId)
        expect(removed?.name == "Inner Copy" && c.item(copyId) == nil, "remove")

        // 2. Store: save → load
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-ws-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkspaceStore(directory: dir)
        var ws = Workspace()
        ws.collections = [c, RequestCollection(name: "Second")]
        ws.environments = [RequestEnvironment(name: "Dev", values: [EnvVariable("base", "https://dev")])]
        ws.globals = [EnvVariable("g", "1")]
        ws.activeEnvironmentId = ws.environments[0].id
        do { try store.save(ws) } catch { expect(false, "save: \(error)"); return }
        let (loaded, problems) = store.load()
        expect(problems.isEmpty, "no problems: \(problems)")
        expect(loaded.collections.map(\.name).sorted() == ["C", "Second"], "collections loaded")
        expect(loaded.collections.first { $0.name == "C" } == c, "collection identical")
        expect(loaded.environments == ws.environments && loaded.globals == ws.globals, "envs and globals")
        expect(loaded.activeEnvironment?.name == "Dev", "active environment")
        expect(loaded.collections.map(\.id) == ws.collections.map(\.id), "collection order kept")

        // 3. A broken file: reported, others loaded, the file left alone
        let broken = dir.appendingPathComponent("collections/broken.json")
        try? Data("{ nope".utf8).write(to: broken)
        let (again, issues) = store.load()
        expect(again.collections.count == 2 && issues.count == 1 && issues[0].contains("broken.json"), "broken file reported: \(issues)")
        try? store.save(again)
        expect((try? String(contentsOf: broken, encoding: .utf8)) == "{ nope", "broken file not overwritten")

        // 4. Deleted collection goes to Trash, not gone
        var fewer = again
        fewer.collections.removeAll { $0.name == "Second" }
        try? store.save(fewer)
        let trash = (try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("Trash").path)) ?? []
        expect(trash.count == 1, "deleted collection in Trash: \(trash)")
        expect(store.load().0.collections.map(\.name) == ["C"], "deleted one not loaded")

        // 5. Empty directory: an empty workspace, no problems
        let fresh = WorkspaceStore(directory: dir.appendingPathComponent("none")).load()
        expect(fresh.0.collections.isEmpty && fresh.1.isEmpty, "fresh start")
    }
}
