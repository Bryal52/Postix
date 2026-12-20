import CryptoKit
import Foundation
import PostixCore

extension Tests {
    /// A file made by PasswordFile.lock(Data("Postix ✓ cross-platform".utf8), password: "correct horse 1", iterations: 20_000), checked
    /// by the Windows version too, so both read each other's files.
    static let crossPlatformFile = """
    POSTIX-ENCRYPTED-1
    5RJ1BxUSCDfzAIXwEcQiKwAATiB70aqlfmcKa5f/mVuLwFu9PDa7+up1/tchRvoAZAZ2mMak14Po
    LL7ueHOEnPomy+3fCzLdjg==
    """

    static func encryptionTests() {
        let fm = FileManager.default
        func tempDir() -> URL { fm.temporaryDirectory.appendingPathComponent("postix-enc-\(UUID().uuidString)") }
        func allFiles(_ dir: URL) -> [URL] { (fm.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "json" } }
        func rawText(_ dir: URL) -> String { allFiles(dir).map { String(decoding: (try? Data(contentsOf: $0)) ?? Data(), as: UTF8.self) }.joined() }
        func sample() -> Workspace {
            var ws = Workspace()
            let req = SavedRequest(name: "Pay-REQ", spec: (try? RequestSpec(curl: "curl 'https://pay.example/v1' -H 'Authorization: Bearer TOKEN-777'")) ?? RequestSpec())
            ws.collections = [RequestCollection(name: "Bank-COLL", variables: [KV("cv", "COLLVAR-1")], items: [.request(req)])]
            let env = RequestEnvironment(name: "Dev-ENV", values: [EnvVariable("base", "https://env.example"), EnvVariable("t", "SECRET-9", type: .secret)])
            ws.environments = [env]
            ws.globals = [EnvVariable("g", "GLOBAL-VAL")]
            ws.activeEnvironmentId = env.id
            return ws
        }
        let words = ["Pay-REQ", "TOKEN-777", "Bank-COLL", "COLLVAR-1", "Dev-ENV", "env.example", "SECRET-9", "GLOBAL-VAL", "pay.example"]

        // 1. Every file is encrypted; nothing readable on disk; reads back the same
        let key = SymmetricKey(size: .bits256)
        let dir = tempDir()
        let ws = sample()
        try? WorkspaceStore(directory: dir, vault: MemoryVault(), fileKey: key).save(ws)
        let raw = rawText(dir)
        check(!allFiles(dir).isEmpty && allFiles(dir).allSatisfy { SealedFile.isSealed((try? Data(contentsOf: $0)) ?? Data()) }, "encryption: every data file is sealed")
        check(words.allSatisfy { !raw.contains($0) }, "encryption: no names, URLs, tokens or values readable on disk")
        let (back, problems) = WorkspaceStore(directory: dir, vault: MemoryVault(), fileKey: key).load()
        check(problems.isEmpty && back.collections == ws.collections && back.globals == ws.globals && back.activeEnvironmentId == ws.activeEnvironmentId,
              "encryption: reads back the same: \(problems)")

        // 2. Older plain files are encrypted on the first load, and their plain text is gone
        let old = tempDir()
        let vault = MemoryVault()
        try? WorkspaceStore(directory: old, vault: vault).save(ws)        // no key: plain JSON, as before 1.2
        try? SecureFile.makeDirectory(old.appendingPathComponent("Trash"))
        try? Data(#"{"name":"Old-TRASH"}"#.utf8).write(to: old.appendingPathComponent("Trash/collections-1-x.json"))
        check(rawText(old).contains("TOKEN-777"), "encryption: the old files are plain (test setup)")
        let (migrated, p2) = WorkspaceStore(directory: old, vault: vault, fileKey: key).load()
        let after = rawText(old)
        check(p2.isEmpty && migrated.collections == ws.collections, "encryption: old files read")
        check((words + ["Old-TRASH"]).allSatisfy { !after.contains($0) }, "encryption: old files and Trash encrypted in place")
        check(WorkspaceStore(directory: old, vault: vault, fileKey: key).load().0.collections == ws.collections, "encryption: migrated files read back")

        // 3. A different key (another Mac user): nothing read, nothing overwritten
        let other = SymmetricKey(size: .bits256)
        func snapshot() -> [String: Data] { Dictionary(uniqueKeysWithValues: allFiles(dir).map { ($0.lastPathComponent, (try? Data(contentsOf: $0)) ?? Data()) }) }
        let before = snapshot()
        let store = WorkspaceStore(directory: dir, vault: MemoryVault(), fileKey: other)
        let (w3, p3) = store.load()
        try? store.save(w3)
        check(p3.count >= 3 && p3.allSatisfy { $0.contains("key this Mac user doesn't have") }, "encryption: wrong key reported: \(p3.first ?? "")")
        check(w3.collections.isEmpty && snapshot() == before, "encryption: files a key can't open are never overwritten")
        check(WorkspaceStore(directory: dir, vault: MemoryVault(), fileKey: key).load().0.collections == ws.collections, "encryption: data still there for the right key")

        // 4. Saving again without changes doesn't rewrite files (fresh nonces would change every byte)
        do {
            let s = WorkspaceStore(directory: dir, vault: MemoryVault(), fileKey: key)
            let w = s.load().0
            let snap = allFiles(dir).map { (try? Data(contentsOf: $0)) ?? Data() }
            try? s.save(w)
            check(allFiles(dir).map { (try? Data(contentsOf: $0)) ?? Data() } == snap, "encryption: unchanged files not rewritten")
        }
        // 5. "Encrypt data files" switched off: encrypted files are still read, and rewritten as plain JSON
        do {
            let (w, p) = WorkspaceStore(directory: dir, vault: MemoryVault(), fileKey: key, seal: false).load()
            let raw = rawText(dir)
            check(p.isEmpty && w.collections == ws.collections && raw.contains("TOKEN-777") && !raw.contains("SECRET-9"),
                  "encryption off: files read and written plain again (secrets stay in the vault)")
            check(allFiles(dir).allSatisfy { !SealedFile.isSealed((try? Data(contentsOf: $0)) ?? Data()) }, "encryption off: no sealed file left")
            let s2 = WorkspaceStore(directory: dir, vault: MemoryVault(), fileKey: key, seal: true)
            _ = s2.load()
            check(words.filter { $0 != "SECRET-9" }.allSatisfy { !rawText(dir).contains($0) }, "encryption on again: files sealed again")
        }
        for d in [dir, old] { try? fm.removeItem(at: d) }

        // 6. Password files
        let plain = Data(#"{"info":{"name":"Shared"},"item":[]}"#.utf8)
        if let text = try? PasswordFile.lock(plain, password: "long enough pw", iterations: 20_000) {
            check(PasswordFile.isLocked(text) && PasswordFile.isLocked(Data(text.utf8)) && !text.contains("Shared"), "password file: locked, nothing readable")
            check((try? PasswordFile.unlock(text, password: "long enough pw")) == plain, "password file: opens with the password")
            do { _ = try PasswordFile.unlock(text, password: "long enough pX"); check(false, "password file: wrong password refused") } catch {
                check((error as? PasswordFile.Failure) == .wrongPassword, "password file: wrong password message")
            }
            var broken = Array(text); broken[30] = broken[30] == "A" ? "B" : "A"
            check((try? PasswordFile.unlock(String(broken), password: "long enough pw")) == nil, "password file: a changed file is refused")
        } else { check(false, "password file: lock") }
        do { _ = try PasswordFile.lock(plain, password: "short"); check(false, "password file: short password refused") } catch {
            check((error as? PasswordFile.Failure) == .shortPassword, "password file: short password message")
        }
        check(!PasswordFile.isLocked(plain), "password file: plain JSON isn't locked")
        if !crossPlatformFile.contains("FIXTURE") {
            check((try? PasswordFile.unlock(crossPlatformFile, password: "correct horse 1")) == Data("Postix ✓ cross-platform".utf8), "password file: the shared Mac/Windows file opens")
        }
    }
}
