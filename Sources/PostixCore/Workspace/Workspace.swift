import CryptoKit
import Foundation

/// Everything the user keeps: collections, environments, globals and which environment is selected.
public struct Workspace: Equatable, Sendable {
    public var collections: [RequestCollection] = []
    public var environments: [RequestEnvironment] = []
    public var globals: [EnvVariable] = []
    public var flows: [Flow] = []
    public var activeEnvironmentId: UUID?

    public init() {}

    public var activeEnvironment: RequestEnvironment? {
        activeEnvironmentId.flatMap { id in environments.first { $0.id == id } }
    }

    public var globalValues: [String: String] {
        RequestEnvironment(name: "Globals", values: globals).dictionary
    }

    public func collection(containing itemId: UUID) -> RequestCollection? {
        collections.first { $0.id == itemId || $0.item(itemId) != nil }
    }
}

/// Saves the workspace as plain JSON files, one per collection and environment, so a damaged file loses only itself.
///
///     <dir>/collections/<id>.json
///     <dir>/environments/<id>.json
///     <dir>/globals.json, <dir>/state.json
///     <dir>/Trash/          deleted collections and environments (never erased)
///
/// Values of Secret rows (environments and globals) go to `vault` (the Keychain for the app's own folder);
/// the JSON keeps the row with an empty value. If the vault refuses a value, it stays in the JSON: nothing is lost.
public final class WorkspaceStore: @unchecked Sendable {
    public let directory: URL
    public let vault: SecretVault?
    /// Secret values the vault holds, as this store last read or wrote them (vault id → value).
    private var vaulted: [String: String] = [:]
    private let lock = NSLock()
    /// Files that failed to load: left alone, never overwritten.
    private var unreadable: Set<String> = []
    private var written: [String: Data] = [:]
    /// The value each file was last written from: an unchanged collection isn't even re-encoded on save
    /// (encoding 12 000 requests took ~270 ms on every save).
    private var savedValues: [String: Any] = [:]
    /// Writes every file encrypted (AES-GCM, SealedFile) when true; plain JSON when false.
    /// Encrypted files are read either way, and rewritten in the chosen form on load.
    public let seal: Bool
    private let keyProvider: () -> SymmetricKey?
    private var keyCache: SymmetricKey??
    /// Fetched on first need only, so the Keychain isn't touched while encryption is off and nothing is encrypted.
    private var fileKey: SymmetricKey? {
        if let k = keyCache { return k }
        let k = keyProvider()
        keyCache = .some(k)
        if k == nil { Log.error("store", "The Keychain gave no data key") }
        return k
    }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Postix")
    }

    /// Without a vault, the app's own folder uses the Keychain; any other folder (tests) keeps secrets in its JSON.
    /// `seal` defaults to the "Encrypt data files" feature for the app's folder, and to "a key was given" elsewhere.
    public init(directory: URL = WorkspaceStore.defaultDirectory, vault: SecretVault? = nil, fileKey: SymmetricKey? = nil, seal: Bool? = nil) {
        self.directory = directory
        let isApp = directory.standardizedFileURL == WorkspaceStore.defaultDirectory.standardizedFileURL
        self.vault = vault ?? (isApp ? KeychainVault.app : nil)
        if let fileKey { keyProvider = { fileKey } } else if isApp { keyProvider = { DataKey.app } } else { keyProvider = { nil } }
        self.seal = seal ?? (isApp ? Features.encryptFiles : fileKey != nil)
    }

    struct Undecryptable: LocalizedError {
        var errorDescription: String? { "it is encrypted with a key this Mac user doesn't have (another Mac or user?)" }
    }

    /// A file's JSON: encrypted files are opened with the key, plain ones are read as they are.
    /// `rewrite` turns true when the file isn't in the chosen form (encrypted or plain) yet.
    private func readFile(_ url: URL, rewrite: inout Bool) throws -> Data {
        let data = try Data(contentsOf: url)
        let sealed = SealedFile.isSealed(data)
        var plain = data
        if sealed {
            guard let key = fileKey, let open = SealedFile.open(data, key: key) else { throw Undecryptable() }
            plain = open
        }
        if sealed == seal { written[cacheKey(url)] = plain } else { rewrite = true }
        return plain
    }

    /// "collections/<id>.json": the same for a file however its folder was spelled (/var vs /private/var).
    private func cacheKey(_ url: URL) -> String { url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent }

    private func encode(_ plain: Data) throws -> Data {
        guard seal, let key = fileKey else { return plain }   // no Keychain key: plain this time, as before 1.2
        return try SealedFile.seal(plain, key: key)
    }

    /// The vault id of a Secret row: its environment (or "globals") and its own id, so copies never share one.
    static func vaultId(_ owner: String, _ row: EnvVariable) -> String { owner + "/" + row.id.uuidString }

    /// Secret rows with an empty value get it from the vault; true when one still has its value in the JSON (older files).
    private func fillSecrets(_ rows: inout [EnvVariable], owner: String) -> Bool {
        guard let vault else { return false }
        var plain = false
        for i in rows.indices where rows[i].type == .secret {
            if !rows[i].value.isEmpty { plain = true; continue }
            let id = Self.vaultId(owner, rows[i])
            if let v = vault.get(id) { rows[i].value = v; vaulted[id] = v }
        }
        return plain
    }

    /// The rows as they go to disk: Secret values moved to the vault (only when it took them).
    private func stashSecrets(_ rows: [EnvVariable], owner: String, keep: inout Set<String>) -> [EnvVariable] {
        guard let vault else { return rows }
        return rows.map { r in
            guard r.type == .secret else { return r }
            let id = Self.vaultId(owner, r)
            keep.insert(id)
            if vaulted[id] != r.value {
                guard vault.set(id, r.value) else {
                    Log.error("store", "Keychain did not take a secret value: it stays in the environment file")
                    vaulted[id] = nil
                    return r
                }
                vaulted[id] = r.value
            }
            var stored = r
            stored.value = ""
            return stored
        }
    }

    struct State: Codable {
        var activeEnvironmentId: UUID?
        var collectionOrder: [UUID] = []
        var environmentOrder: [UUID] = []
        var flowOrder: [UUID]?
    }

    private var collectionsDir: URL { directory.appendingPathComponent("collections") }
    private var environmentsDir: URL { directory.appendingPathComponent("environments") }
    private var flowsDir: URL { directory.appendingPathComponent("flows") }
    private var trashDir: URL { directory.appendingPathComponent("Trash") }
    private var globalsFile: URL { directory.appendingPathComponent("globals.json") }
    private var stateFile: URL { directory.appendingPathComponent("state.json") }

    /// What's on disk, plus a line for each file that couldn't be read.
    public func load() -> (Workspace, [String]) {
        lock.lock(); defer { lock.unlock() }
        var ws = Workspace()
        var problems: [String] = []
        unreadable = []
        var rewrite = false
        var state = State()
        if FileManager.default.fileExists(atPath: stateFile.path) {
            do { state = try JSONDecoder().decode(State.self, from: readFile(stateFile, rewrite: &rewrite)) } catch is Undecryptable {
                unreadable.insert("state.json")
            } catch {}
        }

        let key = fileKey   // one Keychain lookup for all files
        /// Files are opened and decoded in parallel (one per collection), then recorded in order.
        func read<T: Decodable>(_ dir: URL, _ type: T.Type) -> [T] {
            let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            var results = [LoadedFile<T>](repeating: LoadedFile<T>(), count: files.count)
            results.withUnsafeMutableBufferPointer { out in
                let base = out.baseAddress!
                DispatchQueue.concurrentPerform(iterations: files.count) { i in
                    do {
                        let data = try Data(contentsOf: files[i])
                        let sealed = SealedFile.isSealed(data)
                        var plain = data
                        if sealed {
                            guard let key, let open = SealedFile.open(data, key: key) else { throw Undecryptable() }
                            plain = open
                        }
                        base[i] = LoadedFile(value: try JSONDecoder().decode(T.self, from: plain), plain: plain, sealed: sealed)
                    } catch {
                        base[i] = LoadedFile(error: error)
                    }
                }
            }
            var out: [T] = []
            for (url, r) in zip(files, results) {
                if let v = r.value, let plain = r.plain {
                    if r.sealed == seal {
                        written[cacheKey(url)] = plain
                        savedValues[cacheKey(url)] = v   // the first save after launch skips unchanged files too
                    } else { rewrite = true }
                    out.append(v)
                } else {
                    unreadable.insert(url.lastPathComponent)
                    problems.append("Could not read \(dir.lastPathComponent)/\(url.lastPathComponent): \(r.error?.localizedDescription ?? "unknown error")")
                }
            }
            return out
        }
        ws.collections = ordered(read(collectionsDir, RequestCollection.self), state.collectionOrder)
        ws.environments = ordered(read(environmentsDir, RequestEnvironment.self), state.environmentOrder)
        ws.flows = ordered(read(flowsDir, Flow.self), state.flowOrder ?? [])
        if FileManager.default.fileExists(atPath: globalsFile.path) {
            do { ws.globals = try JSONDecoder().decode([EnvVariable].self, from: readFile(globalsFile, rewrite: &rewrite)) } catch {
                unreadable.insert("globals.json")
                problems.append("Could not read globals.json: \(error.localizedDescription)")
            }
        }
        if let id = state.activeEnvironmentId, ws.environments.contains(where: { $0.id == id }) { ws.activeEnvironmentId = id }
        var plainSecrets = fillSecrets(&ws.globals, owner: "globals")
        for i in ws.environments.indices {
            if fillSecrets(&ws.environments[i].values, owner: ws.environments[i].id.uuidString) { plainSecrets = true }
        }
        if plainSecrets || rewrite {   // older version, or "Encrypt data files" switched: rewrite in the chosen form
            do {
                try saveLocked(ws)
                Log.info("store", rewrite ? (seal ? "Encrypted the data files" : "Decrypted the data files (encryption is off)") : "Moved secret values to the Keychain")
            } catch {
                Log.error("store", "Could not update the data files: \(error.localizedDescription)")
            }
        }
        if seal { sealTrash() }
        return (ws, problems)
    }

    public func save(_ ws: Workspace) throws {
        lock.lock(); defer { lock.unlock() }
        try saveLocked(ws)
    }

    private func saveLocked(_ live: Workspace) throws {
        let fm = FileManager.default
        var ws = live
        var keep = Set<String>()
        ws.globals = stashSecrets(live.globals, owner: "globals", keep: &keep)
        for i in ws.environments.indices {
            ws.environments[i].values = stashSecrets(ws.environments[i].values, owner: ws.environments[i].id.uuidString, keep: &keep)
        }
        // Deleted rows and environments, or a row no longer Secret: its Keychain copy goes. Only ids this store
        // has seen are touched, so secrets of files it couldn't read stay.
        for id in vaulted.keys where !keep.contains(id) { vault?.remove(id); vaulted[id] = nil }
        for d in [collectionsDir, environmentsDir, flowsDir] { try SecureFile.makeDirectory(d) }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]

        func sync<T: Encodable & Identifiable & Equatable>(_ items: [T], in dir: URL) throws where T.ID == UUID {
            var keep = Set<String>()
            for item in items {
                let name = item.id.uuidString + ".json"
                keep.insert(name)
                let url = dir.appendingPathComponent(name)
                let key = cacheKey(url)
                // Same value as last written (arrays compare by identity first, so this is nearly free): skip.
                if let prev = savedValues[key] as? T, prev == item, written[key] != nil, fm.fileExists(atPath: url.path) { continue }
                let data = try enc.encode(item)
                // What this store last wrote is remembered, so a save doesn't re-read every file to compare.
                if written[key] == data, fm.fileExists(atPath: url.path) { savedValues[key] = item; continue }
                try SecureFile.write(encode(data), to: url)
                written[key] = data
                savedValues[key] = item
            }
            // Gone from the workspace: move to Trash, never delete.
            for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where url.pathExtension == "json" && !keep.contains(url.lastPathComponent) && !unreadable.contains(url.lastPathComponent) {
                try SecureFile.makeDirectory(trashDir)
                let stamp = Int(Date().timeIntervalSince1970)
                try? fm.moveItem(at: url, to: trashDir.appendingPathComponent("\(dir.lastPathComponent)-\(stamp)-\(url.lastPathComponent)"))
            }
        }
        try sync(ws.collections, in: collectionsDir)
        try sync(ws.environments, in: environmentsDir)
        try sync(ws.flows, in: flowsDir)
        if !unreadable.contains("globals.json") {
            let g = try enc.encode(ws.globals)
            if written[cacheKey(globalsFile)] != g || !fm.fileExists(atPath: globalsFile.path) { try SecureFile.write(encode(g), to: globalsFile); written[cacheKey(globalsFile)] = g }
        }
        let state = State(activeEnvironmentId: ws.activeEnvironmentId, collectionOrder: ws.collections.map(\.id),
                          environmentOrder: ws.environments.map(\.id), flowOrder: ws.flows.map(\.id))
        let st = try enc.encode(state)
        if !unreadable.contains("state.json"), written[cacheKey(stateFile)] != st || !fm.fileExists(atPath: stateFile.path) {
            try SecureFile.write(encode(st), to: stateFile); written[cacheKey(stateFile)] = st
        }
    }

    /// Deleted items in Trash were plain JSON before encryption: encrypt them in place too.
    private func sealTrash() {
        let items = ((try? FileManager.default.contentsOfDirectory(at: trashDir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
        guard !items.isEmpty, let key = fileKey else { return }
        for url in items {
            guard let data = try? Data(contentsOf: url), !SealedFile.isSealed(data), let sealed = try? SealedFile.seal(data, key: key) else { continue }
            try? SecureFile.write(sealed, to: url)
        }
    }

    /// For the Trash: files are kept encrypted (open them with this store's key).
    public func open(_ url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if !SealedFile.isSealed(data) { return data }
        return fileKey.flatMap { SealedFile.open(data, key: $0) }
    }

    private func ordered<T: Identifiable>(_ items: [T], _ order: [UUID]) -> [T] where T.ID == UUID {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return items.enumerated().sorted { a, b in
            (rank[a.element.id] ?? Int.max, a.offset) < (rank[b.element.id] ?? Int.max, b.offset)
        }.map(\.element)
    }
}

/// One data file opened and decoded off the lock (see `WorkspaceStore.load`).
private struct LoadedFile<T> {
    var value: T?
    var plain: Data?
    var sealed = false
    var error: Error?
}
