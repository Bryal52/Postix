import CryptoKit
import Foundation
import PostixCore

extension Tests {
    /// Secret values live in the vault (the Keychain in the app), never in the JSON files; History is encrypted.
    static func keychainTests() {
        let fm = FileManager.default
        func tempDir() -> URL { fm.temporaryDirectory.appendingPathComponent("postix-kc-\(UUID().uuidString)") }
        func fileText(_ dir: URL) -> String {
            let files = (fm.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "json" }
            return files.map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        }

        // 1. Saved: secret value only in the vault; read back on load; plain rows stay in the file
        let dir = tempDir()
        let vault = MemoryVault()
        var env = RequestEnvironment(name: "Dev", values: [EnvVariable("token", "S3CRET-ENV", type: .secret), EnvVariable("base", "https://x.io")])
        var ws = Workspace()
        ws.environments = [env]
        ws.globals = [EnvVariable("gkey", "S3CRET-GLOBAL", type: .secret)]
        try? WorkspaceStore(directory: dir, vault: vault).save(ws)
        let text = fileText(dir)
        expect(!text.contains("S3CRET") && text.contains("x.io"), "secret values not in the JSON files, plain ones are")
        expect(vault.all.values.sorted() == ["S3CRET-ENV", "S3CRET-GLOBAL"], "secret values in the vault: \(vault.all.count)")
        let back = WorkspaceStore(directory: dir, vault: vault).load().0
        expect(back.environments.first?.values.first?.value == "S3CRET-ENV" && back.globals.first?.value == "S3CRET-GLOBAL", "secrets read back from the vault")
        expect(back == ws, "workspace unchanged by the round trip")

        // 2. Row deleted / no longer Secret: its vault copy goes; the value of a non-secret row is in the file again
        do {
            let store = WorkspaceStore(directory: dir, vault: vault)
            var w = store.load().0
            w.environments[0].values[0].type = .default
            w.globals = []
            try? store.save(w)
            expect(vault.all.isEmpty, "vault emptied when rows stop being secret or are deleted: \(vault.all.count)")
            expect(fileText(dir).contains("S3CRET-ENV"), "a row turned plain keeps its value in the file")
        }

        // 3. Older files with plain secrets: moved to the vault on load
        do {
            let d = tempDir()
            try? WorkspaceStore(directory: d).save(ws)                     // no vault: plain JSON, like older versions
            expect(fileText(d).contains("S3CRET-ENV"), "without a vault the value is in the file")
            let v = MemoryVault()
            let loaded = WorkspaceStore(directory: d, vault: v).load().0
            expect(loaded.environments.first?.values.first?.value == "S3CRET-ENV", "old file loads with its secret")
            expect(!fileText(d).contains("S3CRET") && v.all.count == 2, "old plain secrets moved to the vault")
            try? fm.trashItem(at: d, resultingItemURL: nil)
        }

        // 4. A vault that refuses (locked keychain): the value stays in the file, nothing lost
        do {
            let d = tempDir()
            let v = MemoryVault(); v.failing = true
            try? WorkspaceStore(directory: d, vault: v).save(ws)
            expect(fileText(d).contains("S3CRET-ENV"), "refused value kept in the file")
            v.failing = false
            let w = WorkspaceStore(directory: d, vault: v).load().0
            expect(w.environments.first?.values.first?.value == "S3CRET-ENV" && !fileText(d).contains("S3CRET"), "moved once the vault works")
            try? fm.trashItem(at: d, resultingItemURL: nil)
        }

        // 5. Copies of an environment don't share a vault entry; ids the store never saw are left alone
        do {
            let d = tempDir()
            let v = MemoryVault()
            _ = v.set("someone-else/1", "keep me")
            env.values[0].value = "A"
            var copy = env; copy.id = UUID(); copy.name = "Copy"; copy.values[0].value = "B"   // same row ids
            var w = Workspace(); w.environments = [env, copy]
            try? WorkspaceStore(directory: d, vault: v).save(w)
            let back = WorkspaceStore(directory: d, vault: v).load().0
            expect(back.environments.map { $0.values[0].value } == ["A", "B"], "copies keep their own secrets")
            expect(v.get("someone-else/1") == "keep me", "unknown vault entries untouched")
            try? fm.trashItem(at: d, resultingItemURL: nil)
        }
        try? fm.trashItem(at: dir, resultingItemURL: nil)

        // 6. History encrypted with the key; a wrong key moves the file aside instead of erasing it
        do {
            let d = tempDir()
            let file = d.appendingPathComponent("history.json")
            var ex = Execution()
            ex.sent = .init(method: "GET", url: "https://x.io", headers: [Header("Authorization", "Bearer TOKEN-123")], body: nil)
            let item = HistoryItem(name: "t", spec: RequestSpec(), scripts: Scripts(), execution: ex)
            // An older plain file loads, and is encrypted on the next save
            try? HistoryStore(file: file).save([item])
            let key = SymmetricKey(size: .bits256)
            let store = HistoryStore(file: file, key: { key })
            expect(store.load().count == 1, "plain history still loads")
            try? store.save([item])
            let raw = (try? Data(contentsOf: file)) ?? Data()
            expect(SealedFile.isSealed(raw) && raw.range(of: Data("TOKEN-123".utf8)) == nil, "history file encrypted, token not readable")
            expect(HistoryStore(file: file, key: { key }).load().first?.execution.sent?.headers.first?.value == "Bearer TOKEN-123", "encrypted history reads back")
            expect(HistoryStore(file: file, key: { SymmetricKey(size: .bits256) }).load().isEmpty, "wrong key: empty history")
            let aside = ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).filter { $0.hasPrefix("history-unreadable-") }
            expect(aside.count == 1 && !fm.fileExists(atPath: file.path), "unreadable history moved aside, not erased")
            try? fm.trashItem(at: d, resultingItemURL: nil)
        }
    }

    /// The real Keychain, under a test service (run by hand: `postix-check keychain`).
    static func realKeychain() -> Int32 {
        let v = KeychainVault(service: "com.umid.postix.selftest")
        let id = "test/" + UUID().uuidString
        defer { v.remove(id); v.remove("key-" + id) }
        expect(v.set(id, "one") && v.get(id) == "one", "keychain add + read")
        expect(v.set(id, "two") && v.get(id) == "two", "keychain update")
        v.remove(id)
        expect(v.get(id) == nil, "keychain remove")
        let k1 = v.key("key-" + id), k2 = v.key("key-" + id)
        expect(k1 != nil && k1 == k2, "key made once and read back")
        print(failures == 0 ? "keychain: OK" : "keychain: \(failures) failed")
        return failures == 0 ? 0 : 1
    }
}
