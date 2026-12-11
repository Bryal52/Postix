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

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Postix")
    }

    /// Without a vault, the app's own folder uses the Keychain; any other folder (tests) keeps secrets in its JSON.
    public init(directory: URL = WorkspaceStore.defaultDirectory, vault: SecretVault? = nil) {
        self.directory = directory
        self.vault = vault ?? (directory.standardizedFileURL == WorkspaceStore.defaultDirectory.standardizedFileURL ? KeychainVault.app : nil)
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
        let state = (try? Data(contentsOf: stateFile)).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()

        func read<T: Decodable>(_ dir: URL, _ type: T.Type) -> [T] {
            let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            return files.compactMap { url in
                do { return try JSONDecoder().decode(T.self, from: Data(contentsOf: url)) } catch {
                    unreadable.insert(url.lastPathComponent)
                    problems.append("Could not read \(dir.lastPathComponent)/\(url.lastPathComponent): \(error.localizedDescription)")
                    return nil
                }
            }
        }
        ws.collections = ordered(read(collectionsDir, RequestCollection.self), state.collectionOrder)
        ws.environments = ordered(read(environmentsDir, RequestEnvironment.self), state.environmentOrder)
        ws.flows = ordered(read(flowsDir, Flow.self), state.flowOrder ?? [])
        if let data = try? Data(contentsOf: globalsFile) {
            if let g = try? JSONDecoder().decode([EnvVariable].self, from: data) { ws.globals = g } else {
                unreadable.insert("globals.json")
                problems.append("Could not read globals.json")
            }
        }
        if let id = state.activeEnvironmentId, ws.environments.contains(where: { $0.id == id }) { ws.activeEnvironmentId = id }
        var plainSecrets = fillSecrets(&ws.globals, owner: "globals")
        for i in ws.environments.indices {
            if fillSecrets(&ws.environments[i].values, owner: ws.environments[i].id.uuidString) { plainSecrets = true }
        }
        if plainSecrets {   // written by an older version: move those values to the Keychain now
            do { try saveLocked(ws); Log.info("store", "Moved secret values to the Keychain") } catch {
                Log.error("store", "Could not move secrets to the Keychain: \(error.localizedDescription)")
            }
        }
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

        func sync<T: Encodable & Identifiable>(_ items: [T], in dir: URL) throws where T.ID == UUID {
            var keep = Set<String>()
            for item in items {
                let name = item.id.uuidString + ".json"
                keep.insert(name)
                let url = dir.appendingPathComponent(name)
                let data = try enc.encode(item)
                // What this store last wrote is remembered, so a save doesn't re-read every file to compare.
                if written[url.path] == data, fm.fileExists(atPath: url.path) { continue }
                if (try? Data(contentsOf: url)) != data { try SecureFile.write(data, to: url) }
                written[url.path] = data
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
        if !unreadable.contains("globals.json") { try SecureFile.write(enc.encode(ws.globals), to: globalsFile) }
        let state = State(activeEnvironmentId: ws.activeEnvironmentId, collectionOrder: ws.collections.map(\.id),
                          environmentOrder: ws.environments.map(\.id), flowOrder: ws.flows.map(\.id))
        try SecureFile.write(enc.encode(state), to: stateFile)
    }

    private func ordered<T: Identifiable>(_ items: [T], _ order: [UUID]) -> [T] where T.ID == UUID {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return items.enumerated().sorted { a, b in
            (rank[a.element.id] ?? Int.max, a.offset) < (rank[b.element.id] ?? Int.max, b.offset)
        }.map(\.element)
    }
}
