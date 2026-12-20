import CryptoKit
import Foundation

/// Postix's own settings (Online/Offline, …), kept in one file in the data folder that is ALWAYS encrypted
/// (AES-GCM with the data key from the Keychain), whatever the "Encrypt data files" switch says.
/// No key → nothing is written (never plain). A file that can't be opened is set aside, never overwritten,
/// and the defaults are used.
public final class AppSettingsStore: @unchecked Sendable {
    public struct Settings: Codable, Equatable, Sendable {
        /// Offline unless the user chose Online.
        public var online = false
        public init(online: Bool = false) { self.online = online }
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
        }
    }

    public let file: URL
    private let key: () -> SymmetricKey?
    private let lock = NSLock()
    /// What happened on the last load, for the log ("set aside …").
    public private(set) var problem: String?

    public static var defaultFile: URL { WorkspaceStore.defaultDirectory.appendingPathComponent("settings.bin") }
    public static let app = AppSettingsStore(file: defaultFile, key: { DataKey.app })

    public init(file: URL, key: @escaping () -> SymmetricKey?) {
        self.file = file
        self.key = key
    }

    public func load() -> Settings {
        lock.lock(); defer { lock.unlock() }
        problem = nil
        guard let data = try? Data(contentsOf: file) else { return Settings() }
        if let k = key(), let plain = SealedFile.open(data, key: k), let s = try? JSONDecoder().decode(Settings.self, from: plain) {
            return s
        }
        // Wrong key, damaged, or not ours: keep it for the user, start from the defaults.
        let aside = file.deletingLastPathComponent().appendingPathComponent("settings-unreadable-\(Int(Date().timeIntervalSince1970)).bin")
        try? FileManager.default.moveItem(at: file, to: aside)
        problem = "Could not read the settings file; kept it as \(aside.lastPathComponent) and started Offline"
        return Settings()
    }

    /// False when there's no key to encrypt with (then nothing is written).
    @discardableResult
    public func save(_ s: Settings) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let k = key(), let json = try? JSONEncoder().encode(s), let sealed = try? SealedFile.seal(json, key: k) else { return false }
        return (try? SecureFile.write(sealed, to: file)) != nil
    }
}
