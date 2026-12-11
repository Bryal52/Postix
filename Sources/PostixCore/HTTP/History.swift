import CryptoKit
import Foundation

/// One sent request as History keeps it: the request by fields, its scripts, and what happened.
public struct HistoryItem: Codable, Equatable, Identifiable, Sendable {
    public static let bodyLimit = 64 * 1024

    public var id = UUID()
    public var name: String
    public var spec: RequestSpec
    public var scripts: Scripts
    public var execution: Execution
    /// A body was longer than `bodyLimit` and was cut.
    public var truncated = false
    /// Where it came from, to open it again in the same collection.
    public var collectionId: UUID?
    public var requestId: UUID?

    public init(name: String, spec: RequestSpec, scripts: Scripts, execution: Execution,
                collectionId: UUID? = nil, requestId: UUID? = nil) {
        self.name = name; self.spec = spec; self.scripts = scripts; self.execution = execution
        self.collectionId = collectionId; self.requestId = requestId
        if let b = execution.response?.body, b.count > Self.bodyLimit {
            self.execution.response?.body = b.prefix(Self.bodyLimit)
            truncated = true
        }
        if let b = execution.sent?.body, b.count > Self.bodyLimit {
            self.execution.sent?.body = b.prefix(Self.bodyLimit)
            truncated = true
        }
    }

    public var date: Date { execution.date }
}

/// History on disk: one JSON file, newest first.
public final class HistoryStore: @unchecked Sendable {
    public let file: URL
    public let limit: Int

    public static var defaultFile: URL { WorkspaceStore.defaultDirectory.appendingPathComponent("history.json") }

    /// History holds requests as sent, real tokens included: with a key it is stored encrypted (AES-GCM).
    private let keySource: (() -> SymmetricKey?)?
    private var cachedKey: SymmetricKey?
    private let lock = NSLock()

    /// - key: where the encryption key comes from (the Keychain in the app); nil keeps plain JSON.
    public init(file: URL = HistoryStore.defaultFile, limit: Int = 2000, key: (() -> SymmetricKey?)? = nil) {
        self.file = file; self.limit = limit; self.keySource = key
    }

    /// The app's history: encrypted with a key kept in the Keychain.
    public static func app() -> HistoryStore { HistoryStore(key: { KeychainVault.app.key("history-key") }) }

    private func key() -> SymmetricKey? {
        lock.withLock {
            if cachedKey == nil { cachedKey = keySource?() }
            return cachedKey
        }
    }

    public func load() -> [HistoryItem] {
        guard var data = try? Data(contentsOf: file) else { return [] }
        if SealedFile.isSealed(data) {
            guard let k = key(), let plain = SealedFile.open(data, key: k) else {
                // Wrong or missing key: put the file aside (never erase it) and start a new history.
                let aside = file.deletingLastPathComponent().appendingPathComponent("history-unreadable-\(Int(Date().timeIntervalSince1970)).bin")
                try? FileManager.default.moveItem(at: file, to: aside)
                Log.error("history", "Could not decrypt history (no Keychain key?): moved aside as \(aside.lastPathComponent)")
                return []
            }
            data = plain
        }
        return Self.slimmed((try? JSONDecoder().decode([HistoryItem].self, from: data)) ?? [])
    }

    public func save(_ items: [HistoryItem]) throws {
        let json = try JSONEncoder().encode(Array(items.prefix(limit)))
        if keySource != nil, key() == nil { Log.error("history", "No Keychain key: history saved unencrypted") }
        try SecureFile.write(try key().map { try SealedFile.seal(json, key: $0) } ?? json, to: file)
    }

    public static func adding(_ item: HistoryItem, to items: [HistoryItem], limit: Int) -> [HistoryItem] {
        slimmed(Array(([item] + items).prefix(limit)))
    }

    /// Only this many newest items keep their bodies; older ones keep the request, status, headers and timings.
    /// Keeps history.json small (a few MB instead of hundreds), so launch and every Send stay fast.
    public static let fullBodies = 100

    public static func slimmed(_ items: [HistoryItem]) -> [HistoryItem] {
        guard items.count > fullBodies else { return items }
        var out = items
        for i in fullBodies..<out.count {
            let ex = out[i].execution
            guard !(ex.response?.body.isEmpty ?? true) || !(ex.sent?.body?.isEmpty ?? true) else { continue }
            out[i].execution.response?.body = Data()
            out[i].execution.sent?.body = nil
            out[i].execution.note = "Body not kept: History keeps bodies for the \(fullBodies) newest requests"
        }
        return out
    }

    /// History as a collection to export (Postman v2.1): one folder per day, newest first, requests as they were sent.
    public static func collection(_ items: [HistoryItem], name: String = "Postix History", calendar: Calendar = .current) -> RequestCollection {
        let day = DateFormatter(), time = DateFormatter()
        for f in [day, time] { f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = calendar; f.timeZone = calendar.timeZone }
        day.dateFormat = "yyyy-MM-dd"; time.dateFormat = "HH:mm:ss"
        let folders = days(items, calendar: calendar).map { d in
            CollectionItem.folder(Folder(name: day.string(from: d.day), items: d.items.map { h in
                .request(SavedRequest(name: "\(time.string(from: h.date)) \(h.name)", spec: h.spec, scripts: h.scripts))
            }))
        }
        return RequestCollection(name: name, items: folders)
    }

    /// Grouped by calendar day, newest day first; inside a day newest first.
    public static func days(_ items: [HistoryItem], calendar: Calendar = .current) -> [(day: Date, items: [HistoryItem])] {
        let groups = Dictionary(grouping: items) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { day in (day, groups[day]!.sorted { $0.date > $1.date }) }
    }
}
