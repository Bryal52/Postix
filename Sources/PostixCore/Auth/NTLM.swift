import CryptoKit
import Foundation

/// NTLM (MS-NLMP) pieces: the NT hash, NTOWFv2 and NTLMv2 responses, and reading/writing the three messages.
/// The handshake itself is done by URLSession on one connection (see `URLSessionTransport`); these are for checking
/// it, for tests and for servers that need it by hand.
public enum NTLM {
    /// A login for TransportOptions.ntlm: the transport answers the server's NTLM challenges with it.
    public struct Credentials: Codable, Hashable, Sendable {
        public var user: String
        public var password: String
        public var domain: String
        public var workstation: String
        public init(user: String, password: String, domain: String = "", workstation: String = "") {
            self.user = user; self.password = password; self.domain = domain; self.workstation = workstation
        }
        /// "DOMAIN\user" as URLCredential wants it; just "user" without a domain.
        public var qualifiedUser: String { domain.isEmpty ? user : "\(domain)\\\(user)" }
    }

    // MARK: Hashes

    public static func utf16le(_ s: String) -> Data {
        var d = Data(capacity: s.utf16.count * 2)
        for u in s.utf16 { d.append(UInt8(u & 0xff)); d.append(UInt8(u >> 8)) }
        return d
    }

    /// NTOWFv1 = MD4(UTF-16LE(password)).
    public static func ntHash(_ password: String) -> Data { MD4.hash(utf16le(password)) }

    /// NTOWFv2 = HMAC-MD5(NT hash, UTF-16LE(uppercase(user) + domain)).
    public static func ntowfv2(password: String, user: String, domain: String) -> Data {
        hmacMD5(key: ntHash(password), utf16le(user.uppercased() + domain))
    }

    public static func hmacMD5(key: Data, _ data: Data) -> Data {
        Data(HMAC<Insecure.MD5>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    /// NTProofStr = HMAC-MD5(NTOWFv2, serverChallenge ‖ temp), where temp is the NTLMv2 blob.
    public static func ntProof(responseKeyNT: Data, serverChallenge: Data, temp: Data) -> Data {
        hmacMD5(key: responseKeyNT, serverChallenge + temp)
    }

    // MARK: Messages

    public static let signature = Data("NTLMSSP\0".utf8)

    /// Type 2 (CHALLENGE) as a server sends it: target name, flags, an 8-byte challenge, target info.
    public static func challengeMessage(serverChallenge: Data, targetName: String, computer: String, timestamp: Date = Date()) -> Data {
        let target = utf16le(targetName)
        var info = Data()
        func av(_ id: UInt16, _ value: Data) { info += le16(id) + le16(UInt16(value.count)) + value }
        av(2, utf16le(targetName))            // MsvAvNbDomainName
        av(1, utf16le(computer))              // MsvAvNbComputerName
        av(4, utf16le(targetName.lowercased() + ".test"))  // MsvAvDnsDomainName
        av(3, utf16le(computer.lowercased() + "." + targetName.lowercased() + ".test")) // MsvAvDnsComputerName
        av(7, le64(fileTime(timestamp)))      // MsvAvTimestamp
        av(0, Data())                         // MsvAvEOL
        let flags: UInt32 = 0x0000_0001 | 0x0000_0004 | 0x0000_0200 | 0x0000_8000 | 0x0001_0000 | 0x0008_0000
            | 0x0080_0000 | 0x0200_0000 | 0x2000_0000 | 0x8000_0000
        let headerLen = 56
        var m = signature + le32(2)
        m += le16(UInt16(target.count)) + le16(UInt16(target.count)) + le32(UInt32(headerLen))
        m += le32(flags)
        m += serverChallenge
        m += Data(count: 8)
        m += le16(UInt16(info.count)) + le16(UInt16(info.count)) + le32(UInt32(headerLen + target.count))
        m += Data([10, 0, 0x61, 0x4a, 0, 0, 0, 15])   // version 10.0.19041, NTLM revision 15
        return m + target + info
    }

    public static func messageType(_ m: Data) -> UInt32? {
        guard m.count >= 12, m.prefix(8) == signature else { return nil }
        return u32(m, 8)
    }

    /// The parts of a Type 3 (AUTHENTICATE) message a server checks.
    public struct Authenticate: Equatable, Sendable {
        public var lmResponse: Data
        public var ntResponse: Data
        public var domain: String
        public var user: String
        public var workstation: String
    }

    public static func parseAuthenticate(_ m: Data) -> Authenticate? {
        guard messageType(m) == 3, m.count >= 64 else { return nil }
        func field(_ at: Int) -> Data? {
            let len = Int(u16(m, at)), off = Int(u32(m, at + 4))
            guard off + len <= m.count else { return nil }
            return m.subdata(in: (m.startIndex + off)..<(m.startIndex + off + len))
        }
        let unicode = u32(m, 60) & 1 != 0
        func text(_ d: Data?) -> String {
            guard let d else { return "" }
            return unicode ? (String(data: d, encoding: .utf16LittleEndian) ?? "") : String(decoding: d, as: UTF8.self)
        }
        guard let lm = field(12), let nt = field(20) else { return nil }
        return Authenticate(lmResponse: lm, ntResponse: nt, domain: text(field(28)), user: text(field(36)), workstation: text(field(44)))
    }

    /// True when a Type 3 NTLMv2 response was made with `password` for this server challenge.
    public static func verify(_ a: Authenticate, password: String, serverChallenge: Data) -> Bool {
        guard a.ntResponse.count > 16 else { return false }   // NTLMv1 responses are 24 bytes: not accepted
        let proof = a.ntResponse.prefix(16)
        let temp = a.ntResponse.dropFirst(16)
        let key = ntowfv2(password: password, user: a.user, domain: a.domain)
        return ntProof(responseKeyNT: key, serverChallenge: serverChallenge, temp: Data(temp)) == Data(proof)
    }

    // MARK: Little-endian helpers

    static func le16(_ v: UInt16) -> Data { Data([UInt8(v & 0xff), UInt8(v >> 8)]) }
    static func le32(_ v: UInt32) -> Data { Data((0..<4).map { UInt8((v >> (8 * $0)) & 0xff) }) }
    static func le64(_ v: UInt64) -> Data { Data((0..<8).map { UInt8((v >> (8 * UInt64($0))) & 0xff) }) }
    static func u16(_ d: Data, _ at: Int) -> UInt16 { UInt16(d[d.startIndex + at]) | UInt16(d[d.startIndex + at + 1]) << 8 }
    static func u32(_ d: Data, _ at: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(d[d.startIndex + at + $1]) << (8 * UInt32($1)) } }
    /// 100-ns ticks since 1601-01-01.
    static func fileTime(_ date: Date) -> UInt64 { UInt64((date.timeIntervalSince1970 + 11_644_473_600) * 10_000_000) }
}

/// MD4 (RFC 1320): only for the NT hash, which is defined on it.
public enum MD4 {
    public static func hash(_ message: Data) -> Data {
        var a0: UInt32 = 0x67452301, b0: UInt32 = 0xefcdab89, c0: UInt32 = 0x98badcfe, d0: UInt32 = 0x10325476
        var m = [UInt8](message)
        let bitLen = UInt64(message.count) * 8
        m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for i in 0..<8 { m.append(UInt8((bitLen >> (8 * UInt64(i))) & 0xff)) }
        func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }
        for chunk in stride(from: 0, to: m.count, by: 64) {
            var x = [UInt32](repeating: 0, count: 16)
            for i in 0..<16 {
                let j = chunk + i * 4
                x[i] = UInt32(m[j]) | UInt32(m[j + 1]) << 8 | UInt32(m[j + 2]) << 16 | UInt32(m[j + 3]) << 24
            }
            var a = a0, b = b0, c = c0, d = d0
            func f(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (~x & z) }
            func g(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (x & z) | (y & z) }
            func h(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { x ^ y ^ z }
            for i in [0, 4, 8, 12] {
                a = rotl(a &+ f(b, c, d) &+ x[i], 3); d = rotl(d &+ f(a, b, c) &+ x[i + 1], 7)
                c = rotl(c &+ f(d, a, b) &+ x[i + 2], 11); b = rotl(b &+ f(c, d, a) &+ x[i + 3], 19)
            }
            for i in [0, 1, 2, 3] {
                a = rotl(a &+ g(b, c, d) &+ x[i] &+ 0x5a827999, 3); d = rotl(d &+ g(a, b, c) &+ x[i + 4] &+ 0x5a827999, 5)
                c = rotl(c &+ g(d, a, b) &+ x[i + 8] &+ 0x5a827999, 9); b = rotl(b &+ g(c, d, a) &+ x[i + 12] &+ 0x5a827999, 13)
            }
            for i in [0, 2, 1, 3] {
                a = rotl(a &+ h(b, c, d) &+ x[i] &+ 0x6ed9eba1, 3); d = rotl(d &+ h(a, b, c) &+ x[i + 8] &+ 0x6ed9eba1, 9)
                c = rotl(c &+ h(d, a, b) &+ x[i + 4] &+ 0x6ed9eba1, 11); b = rotl(b &+ h(c, d, a) &+ x[i + 12] &+ 0x6ed9eba1, 15)
            }
            a0 = a0 &+ a; b0 = b0 &+ b; c0 = c0 &+ c; d0 = d0 &+ d
        }
        var out = Data()
        for v in [a0, b0, c0, d0] { for i in 0..<4 { out.append(UInt8((v >> (8 * UInt32(i))) & 0xff)) } }
        return out
    }
}
