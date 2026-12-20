import CryptoKit
import Foundation
import Security

/// JWS algorithms Postix can sign with (Postman's "JWT Bearer" list).
public enum JWTAlgorithm: String, Codable, CaseIterable, Sendable {
    case hs256 = "HS256", hs384 = "HS384", hs512 = "HS512"
    case rs256 = "RS256", rs384 = "RS384", rs512 = "RS512"
    case ps256 = "PS256", ps384 = "PS384", ps512 = "PS512"
    case es256 = "ES256", es384 = "ES384"

    /// HMAC with a shared secret; the others sign with a private key.
    public var usesSecret: Bool { rawValue.hasPrefix("HS") }
}

public enum JWTError: Error, LocalizedError, Equatable {
    case payloadNotJSON(String)
    case headerNotJSON(String)
    case badSecret
    case badKey(String)
    case signing(String)

    public var errorDescription: String? {
        switch self {
        case .payloadNotJSON(let m): return "JWT payload is not a JSON object: \(m)"
        case .headerNotJSON(let m): return "JWT header is not a JSON object: \(m)"
        case .badSecret: return "JWT secret is not valid Base64"
        case .badKey(let m): return "JWT private key can't be used: \(m)"
        case .signing(let m): return "JWT could not be signed: \(m)"
        }
    }
}

/// Builds and signs a compact JWS: base64url(header).base64url(payload).base64url(signature).
public enum JWT {
    /// - payload, header: JSON objects as text, {{variables}} already filled. Key order is kept as written.
    /// - now: for "iat" when `addIat` and the payload has none.
    public static func sign(algorithm: JWTAlgorithm, secret: String = "", secretIsBase64: Bool = false, privateKeyPEM: String = "",
                            payload: String, header: String = "{}", addIat: Bool = false, now: Date = Date()) throws -> String {
        var body = try compact(payload.isEmpty ? "{}" : payload) { JWTError.payloadNotJSON($0) }
        if addIat, !hasKey(body, "iat") { body = insert(body, key: "iat", rawValue: String(Int(now.timeIntervalSince1970))) }
        var head = "{\"alg\":\"\(algorithm.rawValue)\",\"typ\":\"JWT\"}"
        let extra = try compact(header.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : header) { JWTError.headerNotJSON($0) }
        if let fields = try? JSONSerialization.jsonObject(with: Data(extra.utf8)) as? [String: Any], !fields.isEmpty {
            // Fields from the extra header win over alg/typ only for typ; alg always matches the signature.
            head = extra
            if !hasKey(head, "typ") { head = insert(head, key: "typ", rawValue: "\"JWT\"", first: true) }
            head = hasKey(head, "alg") ? replacing(head, key: "alg", with: "\"\(algorithm.rawValue)\"")
                                       : insert(head, key: "alg", rawValue: "\"\(algorithm.rawValue)\"", first: true)
        }
        let input = b64url(Data(head.utf8)) + "." + b64url(Data(body.utf8))
        let sig = try signature(Data(input.utf8), algorithm: algorithm, secret: secret, secretIsBase64: secretIsBase64, pem: privateKeyPEM)
        return input + "." + b64url(sig)
    }

    // MARK: Signing

    static func signature(_ data: Data, algorithm a: JWTAlgorithm, secret: String, secretIsBase64: Bool, pem: String) throws -> Data {
        switch a {
        case .hs256, .hs384, .hs512:
            let key: Data
            if secretIsBase64 {
                guard let k = base64Any(secret) else { throw JWTError.badSecret }
                key = k
            } else { key = Data(secret.utf8) }
            let k = SymmetricKey(data: key)
            switch a {
            case .hs256: return Data(HMAC<SHA256>.authenticationCode(for: data, using: k))
            case .hs384: return Data(HMAC<SHA384>.authenticationCode(for: data, using: k))
            default: return Data(HMAC<SHA512>.authenticationCode(for: data, using: k))
            }
        case .es256:
            let key: P256.Signing.PrivateKey
            do { key = try P256.Signing.PrivateKey(pemRepresentation: pem.trimmingCharacters(in: .whitespacesAndNewlines)) }
            catch { throw JWTError.badKey("ES256 needs a P-256 EC private key in PEM (\(error.localizedDescription))") }
            return try key.signature(for: data).rawRepresentation
        case .es384:
            let key: P384.Signing.PrivateKey
            do { key = try P384.Signing.PrivateKey(pemRepresentation: pem.trimmingCharacters(in: .whitespacesAndNewlines)) }
            catch { throw JWTError.badKey("ES384 needs a P-384 EC private key in PEM (\(error.localizedDescription))") }
            return try key.signature(for: data).rawRepresentation
        case .rs256, .rs384, .rs512, .ps256, .ps384, .ps512:
            let key = try rsaPrivateKey(pem)
            let alg: SecKeyAlgorithm
            switch a {
            case .rs256: alg = .rsaSignatureMessagePKCS1v15SHA256
            case .rs384: alg = .rsaSignatureMessagePKCS1v15SHA384
            case .rs512: alg = .rsaSignatureMessagePKCS1v15SHA512
            case .ps256: alg = .rsaSignatureMessagePSSSHA256
            case .ps384: alg = .rsaSignatureMessagePSSSHA384
            default: alg = .rsaSignatureMessagePSSSHA512
            }
            var err: Unmanaged<CFError>?
            guard let sig = SecKeyCreateSignature(key, alg, data as CFData, &err) as Data? else {
                throw JWTError.signing((err?.takeRetainedValue()).map { CFErrorCopyDescription($0) as String } ?? "unknown error")
            }
            return sig
        }
    }

    /// An RSA private key from PEM: "RSA PRIVATE KEY" (PKCS#1) or "PRIVATE KEY" (PKCS#8). Never stored anywhere.
    static func rsaPrivateKey(_ pem: String) throws -> SecKey {
        guard let (label, der) = pemBlock(pem) else { throw JWTError.badKey("paste the key in PEM (-----BEGIN … PRIVATE KEY-----)") }
        let pkcs1: Data
        switch label {
        case "RSA PRIVATE KEY": pkcs1 = der
        case "PRIVATE KEY":
            guard let inner = pkcs8Inner(der) else { throw JWTError.badKey("not a PKCS#8 private key") }
            pkcs1 = inner
        case "ENCRYPTED PRIVATE KEY": throw JWTError.badKey("the key is encrypted; export it without a password")
        default: throw JWTError.badKey("RS/PS algorithms need an RSA private key, got \"\(label)\"")
        }
        let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &err) else {
            throw JWTError.badKey((err?.takeRetainedValue()).map { CFErrorCopyDescription($0) as String } ?? "not an RSA key")
        }
        return key
    }

    static func pemBlock(_ pem: String) -> (String, Data)? {
        let lines = pem.replacingOccurrences(of: "\r", with: "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let start = lines.firstIndex(where: { $0.hasPrefix("-----BEGIN ") }) else { return nil }
        let label = lines[start].replacingOccurrences(of: "-----BEGIN ", with: "").replacingOccurrences(of: "-----", with: "")
        guard let end = lines[(start + 1)...].firstIndex(where: { $0.hasPrefix("-----END ") }) else { return nil }
        let b64 = lines[(start + 1)..<end].filter { !$0.contains(":") }.joined()
        guard let der = Data(base64Encoded: b64) else { return nil }
        return (label, der)
    }

    /// PKCS#8: SEQUENCE { INTEGER version, SEQUENCE algorithm, OCTET STRING privateKey } → privateKey.
    static func pkcs8Inner(_ der: Data) -> Data? {
        var r = DERReader(Array(der))
        guard let seq = r.read(tag: 0x30) else { return nil }
        var s = DERReader(seq)
        guard s.read(tag: 0x02) != nil, s.read(tag: 0x30) != nil, let key = s.read(tag: 0x04) else { return nil }
        return Data(key)
    }

    struct DERReader {
        var bytes: [UInt8]
        var i = 0
        init(_ b: [UInt8]) { bytes = b }
        mutating func read(tag: UInt8) -> [UInt8]? {
            guard i < bytes.count, bytes[i] == tag, i + 1 < bytes.count else { return nil }
            i += 1
            var len = Int(bytes[i]); i += 1
            if len & 0x80 != 0 {
                let n = len & 0x7f
                guard n <= 4, i + n <= bytes.count else { return nil }
                len = 0
                for _ in 0..<n { len = len << 8 | Int(bytes[i]); i += 1 }
            }
            guard i + len <= bytes.count else { return nil }
            defer { i += len }
            return Array(bytes[i..<(i + len)])
        }
    }

    // MARK: JSON text kept in the user's key order

    /// Checks `text` is a JSON object and drops the whitespace between tokens.
    static func compact(_ text: String, error makeError: (String) -> JWTError) throws -> String {
        do {
            guard try JSONSerialization.jsonObject(with: Data(text.utf8)) is [String: Any] else { throw makeError("not an object") }
        } catch let e as JWTError { throw e } catch {
            throw makeError((error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription)
        }
        var out = "", inString = false, escaped = false
        out.reserveCapacity(text.count)
        for ch in text {
            if inString {
                out.append(ch)
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
            } else if ch == "\"" { inString = true; out.append(ch) }
            else if !ch.isWhitespace { out.append(ch) }
        }
        return out
    }

    /// A top-level key of a compact JSON object (only depth 1 counts).
    static func hasKey(_ compact: String, _ key: String) -> Bool { topLevelKeyRange(compact, key) != nil }

    static func insert(_ compact: String, key: String, rawValue: String, first: Bool = false) -> String {
        let pair = "\"\(key)\":\(rawValue)"
        if compact == "{}" { return "{\(pair)}" }
        return first ? "{" + pair + "," + compact.dropFirst() : String(compact.dropLast()) + "," + pair + "}"
    }

    static func replacing(_ compact: String, key: String, with rawValue: String) -> String {
        guard let r = topLevelKeyRange(compact, key) else { return compact }
        // r covers `"key":value`
        return compact.replacingCharacters(in: r, with: "\"\(key)\":\(rawValue)")
    }

    /// The range of `"key":value` at depth 1.
    static func topLevelKeyRange(_ s: String, _ key: String) -> Range<String.Index>? {
        let chars = Array(s)
        var depth = 0, i = 0
        var expectKey = false
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                let start = i
                var j = i + 1, esc = false
                while j < chars.count { if esc { esc = false } else if chars[j] == "\\" { esc = true } else if chars[j] == "\"" { break }; j += 1 }
                let text = String(chars[(i + 1)..<min(j, chars.count)])
                i = j + 1
                if depth == 1, expectKey, i < chars.count, chars[i] == ":" {
                    expectKey = false
                    if text == key {
                        // value ends at the next , or } at depth 1
                        var k = i + 1, d = 0, inStr = false, e2 = false
                        while k < chars.count {
                            let ch = chars[k]
                            if inStr { if e2 { e2 = false } else if ch == "\\" { e2 = true } else if ch == "\"" { inStr = false } }
                            else if ch == "\"" { inStr = true }
                            else if ch == "{" || ch == "[" { d += 1 }
                            else if ch == "}" || ch == "]" { if d == 0 { break }; d -= 1 }
                            else if ch == ",", d == 0 { break }
                            k += 1
                        }
                        let a = s.index(s.startIndex, offsetBy: start), b = s.index(s.startIndex, offsetBy: k)
                        return a..<b
                    }
                }
                continue
            }
            if c == "{" || c == "[" { depth += 1; if depth == 1 && c == "{" { expectKey = true } }
            else if c == "}" || c == "]" { depth -= 1 }
            else if c == ",", depth == 1 { expectKey = true }
            i += 1
        }
        return nil
    }

    // MARK: Base64

    public static func b64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Standard or URL-safe Base64, padding optional.
    public static func base64Any(_ s: String) -> Data? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }

    /// The token for a request: the auth's fields with {{variables}} filled by `fill`.
    public static func token(for a: RequestAuth, fill: (String) -> String, now: Date = Date()) throws -> String {
        try sign(algorithm: a.jwtAlgorithm, secret: fill(a.jwtSecret), secretIsBase64: a.jwtSecretBase64,
                 privateKeyPEM: fill(a.jwtPrivateKey), payload: fill(a.jwtPayload), header: fill(a.jwtHeader), addIat: a.jwtAddIat, now: now)
    }
}
