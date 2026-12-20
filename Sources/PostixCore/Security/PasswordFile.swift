import CommonCrypto
import CryptoKit
import Foundation

/// A file locked with a password, to pass a collection or an environment to someone or keep a backup.
/// Text, so it survives mail and chats: a header line, then base64 of salt(16) · iterations(4, big-endian) · AES-GCM
/// (nonce · ciphertext · tag). The key is PBKDF2-HMAC-SHA256 of the password. The Windows version reads and writes the same.
public enum PasswordFile {
    public static let header = "POSTIX-ENCRYPTED-1"
    public static let iterations: UInt32 = 600_000
    public static let minimumPasswordLength = 8

    public enum Failure: LocalizedError, Equatable {
        case shortPassword, wrongPassword, damaged
        public var errorDescription: String? {
            switch self {
            case .shortPassword: return "The password needs at least \(PasswordFile.minimumPasswordLength) characters"
            case .wrongPassword: return "Wrong password, or the file was changed"
            case .damaged: return "This isn't a Postix password file, or it's damaged"
            }
        }
    }

    public static func isLocked(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(header)
    }

    public static func isLocked(_ data: Data) -> Bool { data.prefix(64).starts(with: Data(header.utf8)) || isLocked(String(decoding: data.prefix(80), as: UTF8.self)) }

    public static func lock(_ plain: Data, password: String, iterations: UInt32 = iterations) throws -> String {
        guard password.count >= minimumPasswordLength else { throw Failure.shortPassword }
        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let key = try derive(password, salt: salt, iterations: iterations)
        guard let combined = try AES.GCM.seal(plain, using: key).combined else { throw Failure.damaged }
        var iter = iterations.bigEndian
        let payload = salt + Data(bytes: &iter, count: 4) + combined
        return header + "\n" + payload.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed]) + "\n"
    }

    public static func unlock(_ text: String, password: String) throws -> Data {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix(header) else { throw Failure.damaged }
        let b64 = t.dropFirst(header.count).filter { !$0.isWhitespace }
        guard let payload = Data(base64Encoded: String(b64)), payload.count > 16 + 4 + 12 + 16 else { throw Failure.damaged }
        let salt = payload.prefix(16)
        let iter = payload.dropFirst(16).prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard iter >= 10_000, iter <= 10_000_000 else { throw Failure.damaged }
        let key = try derive(password, salt: Data(salt), iterations: iter)
        guard let box = try? AES.GCM.SealedBox(combined: payload.dropFirst(20)) else { throw Failure.damaged }
        guard let plain = try? AES.GCM.open(box, using: key) else { throw Failure.wrongPassword }
        return plain
    }

    static func derive(_ password: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        let pw = Array(password.utf8)
        var out = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { s in
            pw.withUnsafeBufferPointer { p in
                p.baseAddress!.withMemoryRebound(to: CChar.self, capacity: max(pw.count, 1)) { cp in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), cp, pw.count,
                                         s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &out, 32)
                }
            }
        }
        guard status == kCCSuccess else { throw Failure.damaged }
        return SymmetricKey(data: out)
    }
}
