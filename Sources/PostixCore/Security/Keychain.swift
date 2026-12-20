import CryptoKit
import Foundation
import Security

/// Where secret values live instead of the JSON files: the macOS Keychain in the app, memory in tests.
public protocol SecretVault: AnyObject, Sendable {
    func get(_ id: String) -> String?
    /// False when it could not be stored (keychain locked, access denied): the caller keeps the value elsewhere.
    @discardableResult func set(_ id: String, _ value: String) -> Bool
    func remove(_ id: String)
}

/// Generic passwords in the login keychain, one per secret row (account = the row's id).
/// The app is signed with a designated requirement of its bundle id only, so new builds read them without a prompt.
public final class KeychainVault: SecretVault, @unchecked Sendable {
    public let service: String
    public static let app = KeychainVault(service: "com.umid.postix.secrets")

    public init(service: String) { self.service = service }

    private func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id]
    }

    public func get(_ id: String) -> String? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    @discardableResult
    public func set(_ id: String, _ value: String) -> Bool {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query(id)
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "Postix secret"
        add[kSecAttrDescription as String] = "Postix variable value"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    public func remove(_ id: String) { SecItemDelete(query(id) as CFDictionary) }

}

public extension SecretVault {
    /// A random 256-bit key kept under `id`, made on first use; nil when the vault can't be used.
    func key(_ id: String) -> SymmetricKey? {
        if let s = get(id), let d = Data(base64Encoded: s), d.count == 32 { return SymmetricKey(data: d) }
        let k = SymmetricKey(size: .bits256)
        let b64 = k.withUnsafeBytes { Data($0).base64EncodedString() }
        return set(id, b64) && get(id) == b64 ? k : nil
    }
}

/// Features that can be switched on and off in Settings → Features (all off until switched on).
public enum Features {
    public static let encryptFilesKey = "feature.encryptFiles"
    public static let passwordExportKey = "feature.passwordExport"
    public static let appLockKey = "feature.appLock"
    /// Collections, environments, globals, flows, tabs and state written encrypted (key in the Keychain).
    public static var encryptFiles: Bool { UserDefaults.standard.bool(forKey: encryptFilesKey) }
    /// "Export with Password…" in the collection and environment menus.
    public static var passwordExport: Bool { UserDefaults.standard.bool(forKey: passwordExportKey) }
    /// "Lock Postix with Touch ID" in the Postix menu.
    public static var appLock: Bool { UserDefaults.standard.bool(forKey: appLockKey) }
}

/// The key that encrypts Postix's data files (collections, environments, globals, flows, tabs, state).
public enum DataKey {
    public static let id = "data-key"
    nonisolated(unsafe) private static var cached: SymmetricKey?
    private static let lock = NSLock()
    /// The app's key from the Keychain, made on first use; nil when the Keychain can't be used.
    public static var app: SymmetricKey? {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        cached = KeychainVault.app.key(id)
        return cached
    }
}

/// For tests and previews: nothing leaves the process.
public final class MemoryVault: SecretVault, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]
    /// Makes `set` fail, as a locked keychain would.
    public var failing = false
    public init() {}
    public var all: [String: String] { lock.withLock { items } }
    public func get(_ id: String) -> String? { lock.withLock { items[id] } }
    public func set(_ id: String, _ value: String) -> Bool { lock.withLock { if failing { return false }; items[id] = value; return true } }
    public func remove(_ id: String) { lock.withLock { _ = items.removeValue(forKey: id) } }
}

/// Files encrypted with AES-GCM: "PSTX1" + nonce + ciphertext + tag.
public enum SealedFile {
    static let magic = Data("PSTX1".utf8)

    public static func seal(_ plain: Data, key: SymmetricKey) throws -> Data {
        guard let combined = try AES.GCM.seal(plain, using: key).combined else { throw CocoaError(.fileWriteUnknown) }
        return magic + combined
    }

    public static func isSealed(_ data: Data) -> Bool { data.starts(with: magic) }

    /// nil when the key doesn't fit or the file was changed.
    public static func open(_ data: Data, key: SymmetricKey) -> Data? {
        guard isSealed(data), let box = try? AES.GCM.SealedBox(combined: data.dropFirst(magic.count)) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }
}
