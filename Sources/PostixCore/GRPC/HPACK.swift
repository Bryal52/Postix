import Foundation

/// HPACK (RFC 7541): HTTP/2 header compression. We send literals only (never indexed, no Huffman),
/// and read everything a server may send: static and dynamic table, Huffman strings, table size updates.
public struct HPACK {
    public enum Failure: Error, Equatable { case truncated, badIndex(Int), badHuffman, tooLarge }

    // MARK: Encoding

    /// One header block of literal fields "without indexing", names lower-cased as HTTP/2 wants.
    public static func encode(_ headers: [(String, String)]) -> Data {
        var out = Data()
        for (name, value) in headers {
            out.append(0x00)   // literal without indexing, new name
            string(Array(name.lowercased().utf8), into: &out)
            string(Array(value.utf8), into: &out)
        }
        return out
    }

    private static func string(_ bytes: [UInt8], into out: inout Data) {
        integer(bytes.count, prefix: 7, flags: 0, into: &out)
        out.append(contentsOf: bytes)
    }

    static func integer(_ v: Int, prefix: Int, flags: UInt8, into out: inout Data) {
        let max = (1 << prefix) - 1
        if v < max { out.append(flags | UInt8(v)); return }
        out.append(flags | UInt8(max))
        var rest = v - max
        while rest >= 128 { out.append(UInt8(rest % 128 + 128)); rest /= 128 }
        out.append(UInt8(rest))
    }

    // MARK: Decoding

    /// Header lists come in blocks; the dynamic table lives across them for the whole connection.
    public final class Decoder {
        private var table: [(String, String)] = []
        private var size = 0
        private var maxSize = 4096
        public init() {}

        public func decode(_ block: Data) throws -> [(String, String)] {
            let b = [UInt8](block)
            var i = 0, out: [(String, String)] = []
            while i < b.count {
                let c = b[i]
                if c & 0x80 != 0 {                       // indexed field
                    let idx = try HPACK.readInt(b, &i, prefix: 7)
                    out.append(try entry(idx))
                } else if c & 0x40 != 0 {                // literal with incremental indexing
                    let idx = try HPACK.readInt(b, &i, prefix: 6)
                    let name = idx == 0 ? try HPACK.readString(b, &i) : try entry(idx).0
                    let value = try HPACK.readString(b, &i)
                    out.append((name, value))
                    add(name, value)
                } else if c & 0x20 != 0 {                // dynamic table size update
                    maxSize = try HPACK.readInt(b, &i, prefix: 5)
                    evict()
                } else {                                  // literal without indexing / never indexed
                    let idx = try HPACK.readInt(b, &i, prefix: 4)
                    let name = idx == 0 ? try HPACK.readString(b, &i) : try entry(idx).0
                    let value = try HPACK.readString(b, &i)
                    out.append((name, value))
                }
            }
            return out
        }

        private func entry(_ idx: Int) throws -> (String, String) {
            if idx >= 1 && idx <= HPACK.staticTable.count { return HPACK.staticTable[idx - 1] }
            let d = idx - HPACK.staticTable.count - 1
            guard idx > 0, d >= 0, d < table.count else { throw Failure.badIndex(idx) }
            return table[d]
        }

        private func add(_ name: String, _ value: String) {
            let s = name.utf8.count + value.utf8.count + 32
            table.insert((name, value), at: 0)
            size += s
            evict()
        }

        private func evict() {
            while size > maxSize, let last = table.popLast() { size -= last.0.utf8.count + last.1.utf8.count + 32 }
        }
    }

    static func readInt(_ b: [UInt8], _ i: inout Int, prefix: Int) throws -> Int {
        guard i < b.count else { throw Failure.truncated }
        let max = (1 << prefix) - 1
        var v = Int(b[i]) & max
        i += 1
        if v < max { return v }
        var shift = 0
        while true {
            guard i < b.count else { throw Failure.truncated }
            let c = Int(b[i]); i += 1
            v += (c & 0x7F) << shift
            shift += 7
            if shift > 28 { throw Failure.tooLarge }
            if c & 0x80 == 0 { return v }
        }
    }

    static func readString(_ b: [UInt8], _ i: inout Int) throws -> String {
        guard i < b.count else { throw Failure.truncated }
        let huffman = b[i] & 0x80 != 0
        let n = try readInt(b, &i, prefix: 7)
        guard i + n <= b.count else { throw Failure.truncated }
        let raw = Array(b[i..<i + n])
        i += n
        let bytes = huffman ? try huffmanDecode(raw) : raw
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Huffman (RFC 7541 Appendix B)

    public static func huffmanDecode(_ input: [UInt8]) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(input.count * 8 / 5)
        var node = 0, bits = 0, ones = true
        let tree = huffmanTree
        for byte in input {
            for k in stride(from: 7, through: 0, by: -1) {
                let bit = Int((byte >> UInt8(k)) & 1)
                node = tree[node].next[bit]
                guard node > 0 else { throw Failure.badHuffman }
                bits += 1
                ones = ones && bit == 1
                if let sym = tree[node].symbol {
                    guard sym != 256 else { throw Failure.badHuffman }   // EOS inside the string
                    out.append(UInt8(sym))
                    node = 0; bits = 0; ones = true
                }
            }
        }
        // Padding: up to 7 bits, all ones (a prefix of EOS).
        guard bits <= 7, ones else { throw Failure.badHuffman }
        return out
    }

    /// For tests: the Huffman form of a string.
    public static func huffmanEncode(_ s: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [], acc: UInt64 = 0, n = 0
        for c in s {
            acc = (acc << UInt64(huffmanLengths[Int(c)])) | UInt64(huffmanCodes[Int(c)])
            n += Int(huffmanLengths[Int(c)])
            while n >= 8 { n -= 8; out.append(UInt8((acc >> UInt64(n)) & 0xFF)) }
        }
        if n > 0 { out.append(UInt8(((acc << UInt64(8 - n)) | ((1 << UInt64(8 - n)) - 1)) & 0xFF)) }
        return out
    }

    struct Node { var next = [0, 0]; var symbol: Int? }

    static let huffmanTree: [Node] = {
        var nodes = [Node()]
        for sym in 0..<257 {
            let code = huffmanCodes[sym], len = Int(huffmanLengths[sym])
            var n = 0
            for k in stride(from: len - 1, through: 0, by: -1) {
                let bit = Int((code >> UInt32(k)) & 1)
                if nodes[n].next[bit] == 0 { nodes.append(Node()); nodes[n].next[bit] = nodes.count - 1 }
                n = nodes[n].next[bit]
            }
            nodes[n].symbol = sym
        }
        return nodes
    }()

    static let huffmanCodes: [UInt32] = [0x1ff8, 0x7fffd8, 0xfffffe2, 0xfffffe3, 0xfffffe4, 0xfffffe5, 0xfffffe6, 0xfffffe7, 0xfffffe8, 0xffffea, 0x3ffffffc, 0xfffffe9, 0xfffffea, 0x3ffffffd, 0xfffffeb, 0xfffffec, 0xfffffed, 0xfffffee, 0xfffffef, 0xffffff0, 0xffffff1, 0xffffff2, 0x3ffffffe, 0xffffff3, 0xffffff4, 0xffffff5, 0xffffff6, 0xffffff7, 0xffffff8, 0xffffff9, 0xffffffa, 0xffffffb, 0x14, 0x3f8, 0x3f9, 0xffa, 0x1ff9, 0x15, 0xf8, 0x7fa, 0x3fa, 0x3fb, 0xf9, 0x7fb, 0xfa, 0x16, 0x17, 0x18, 0x0, 0x1, 0x2, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f, 0x5c, 0xfb, 0x7ffc, 0x20, 0xffb, 0x3fc, 0x1ffa, 0x21, 0x5d, 0x5e, 0x5f, 0x60, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x6b, 0x6c, 0x6d, 0x6e, 0x6f, 0x70, 0x71, 0x72, 0xfc, 0x73, 0xfd, 0x1ffb, 0x7fff0, 0x1ffc, 0x3ffc, 0x22, 0x7ffd, 0x3, 0x23, 0x4, 0x24, 0x5, 0x25, 0x26, 0x27, 0x6, 0x74, 0x75, 0x28, 0x29, 0x2a, 0x7, 0x2b, 0x76, 0x2c, 0x8, 0x9, 0x2d, 0x77, 0x78, 0x79, 0x7a, 0x7b, 0x7ffe, 0x7fc, 0x3ffd, 0x1ffd, 0xffffffc, 0xfffe6, 0x3fffd2, 0xfffe7, 0xfffe8, 0x3fffd3, 0x3fffd4, 0x3fffd5, 0x7fffd9, 0x3fffd6, 0x7fffda, 0x7fffdb, 0x7fffdc, 0x7fffdd, 0x7fffde, 0xffffeb, 0x7fffdf, 0xffffec, 0xffffed, 0x3fffd7, 0x7fffe0, 0xffffee, 0x7fffe1, 0x7fffe2, 0x7fffe3, 0x7fffe4, 0x1fffdc, 0x3fffd8, 0x7fffe5, 0x3fffd9, 0x7fffe6, 0x7fffe7, 0xffffef, 0x3fffda, 0x1fffdd, 0xfffe9, 0x3fffdb, 0x3fffdc, 0x7fffe8, 0x7fffe9, 0x1fffde, 0x7fffea, 0x3fffdd, 0x3fffde, 0xfffff0, 0x1fffdf, 0x3fffdf, 0x7fffeb, 0x7fffec, 0x1fffe0, 0x1fffe1, 0x3fffe0, 0x1fffe2, 0x7fffed, 0x3fffe1, 0x7fffee, 0x7fffef, 0xfffea, 0x3fffe2, 0x3fffe3, 0x3fffe4, 0x7ffff0, 0x3fffe5, 0x3fffe6, 0x7ffff1, 0x3ffffe0, 0x3ffffe1, 0xfffeb, 0x7fff1, 0x3fffe7, 0x7ffff2, 0x3fffe8, 0x1ffffec, 0x3ffffe2, 0x3ffffe3, 0x3ffffe4, 0x7ffffde, 0x7ffffdf, 0x3ffffe5, 0xfffff1, 0x1ffffed, 0x7fff2, 0x1fffe3, 0x3ffffe6, 0x7ffffe0, 0x7ffffe1, 0x3ffffe7, 0x7ffffe2, 0xfffff2, 0x1fffe4, 0x1fffe5, 0x3ffffe8, 0x3ffffe9, 0xffffffd, 0x7ffffe3, 0x7ffffe4, 0x7ffffe5, 0xfffec, 0xfffff3, 0xfffed, 0x1fffe6, 0x3fffe9, 0x1fffe7, 0x1fffe8, 0x7ffff3, 0x3fffea, 0x3fffeb, 0x1ffffee, 0x1ffffef, 0xfffff4, 0xfffff5, 0x3ffffea, 0x7ffff4, 0x3ffffeb, 0x7ffffe6, 0x3ffffec, 0x3ffffed, 0x7ffffe7, 0x7ffffe8, 0x7ffffe9, 0x7ffffea, 0x7ffffeb, 0xffffffe, 0x7ffffec, 0x7ffffed, 0x7ffffee, 0x7ffffef, 0x7fffff0, 0x3ffffee, 0x3fffffff]
    static let huffmanLengths: [UInt8] = [13, 23, 28, 28, 28, 28, 28, 28, 28, 24, 30, 28, 28, 30, 28, 28, 28, 28, 28, 28, 28, 28, 30, 28, 28, 28, 28, 28, 28, 28, 28, 28, 6, 10, 10, 12, 13, 6, 8, 11, 10, 10, 8, 11, 8, 6, 6, 6, 5, 5, 5, 6, 6, 6, 6, 6, 6, 6, 7, 8, 15, 6, 12, 10, 13, 6, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 8, 7, 8, 13, 19, 13, 14, 6, 15, 5, 6, 5, 6, 5, 6, 6, 6, 5, 7, 7, 6, 6, 6, 5, 6, 7, 6, 5, 5, 6, 7, 7, 7, 7, 7, 15, 11, 14, 13, 28, 20, 22, 20, 20, 22, 22, 22, 23, 22, 23, 23, 23, 23, 23, 24, 23, 24, 24, 22, 23, 24, 23, 23, 23, 23, 21, 22, 23, 22, 23, 23, 24, 22, 21, 20, 22, 22, 23, 23, 21, 23, 22, 22, 24, 21, 22, 23, 23, 21, 21, 22, 21, 23, 22, 23, 23, 20, 22, 22, 22, 23, 22, 22, 23, 26, 26, 20, 19, 22, 23, 22, 25, 26, 26, 26, 27, 27, 26, 24, 25, 19, 21, 26, 27, 27, 26, 27, 24, 21, 21, 26, 26, 28, 27, 27, 27, 20, 24, 20, 21, 22, 21, 21, 23, 22, 22, 25, 25, 24, 24, 26, 23, 26, 27, 26, 26, 27, 27, 27, 27, 27, 28, 27, 27, 27, 27, 27, 26, 30]

    static let staticTable: [(String, String)] = [
        (":authority", ""),
        (":method", "GET"),
        (":method", "POST"),
        (":path", "/"),
        (":path", "/index.html"),
        (":scheme", "http"),
        (":scheme", "https"),
        (":status", "200"),
        (":status", "204"),
        (":status", "206"),
        (":status", "304"),
        (":status", "400"),
        (":status", "404"),
        (":status", "500"),
        ("accept-charset", ""),
        ("accept-encoding", "gzip, deflate"),
        ("accept-language", ""),
        ("accept-ranges", ""),
        ("accept", ""),
        ("access-control-allow-origin", ""),
        ("age", ""),
        ("allow", ""),
        ("authorization", ""),
        ("cache-control", ""),
        ("content-disposition", ""),
        ("content-encoding", ""),
        ("content-language", ""),
        ("content-length", ""),
        ("content-location", ""),
        ("content-range", ""),
        ("content-type", ""),
        ("cookie", ""),
        ("date", ""),
        ("etag", ""),
        ("expect", ""),
        ("expires", ""),
        ("from", ""),
        ("host", ""),
        ("if-match", ""),
        ("if-modified-since", ""),
        ("if-none-match", ""),
        ("if-range", ""),
        ("if-unmodified-since", ""),
        ("last-modified", ""),
        ("link", ""),
        ("location", ""),
        ("max-forwards", ""),
        ("proxy-authenticate", ""),
        ("proxy-authorization", ""),
        ("range", ""),
        ("referer", ""),
        ("refresh", ""),
        ("retry-after", ""),
        ("server", ""),
        ("set-cookie", ""),
        ("strict-transport-security", ""),
        ("transfer-encoding", ""),
        ("user-agent", ""),
        ("vary", ""),
        ("via", ""),
        ("www-authenticate", ""),
    ]
}
