import Foundation

/// Time-based UUID v1 (RFC 9562), like `uuid.v1()` in Node:
/// 60-bit time in 100 ns steps since 1582-10-15, a random clock sequence and a random node
/// with the multicast bit set (so it never looks like a real MAC address).
/// Ids made in a row are always different and grow in time order.
public enum UUIDv1 {
    private static let lock = NSLock()
    private static var lastTicks: UInt64 = 0
    private static var clockSeq = UInt16.random(in: 0...0x3FFF)
    private static let node: [UInt8] = {
        var n = (0..<6).map { _ in UInt8.random(in: 0...255) }
        n[0] |= 0x01
        return n
    }()

    /// 100 ns intervals between 1582-10-15 and 1970-01-01.
    private static let gregorianOffset: UInt64 = 0x01B2_1DD2_1381_4000

    public static func make(date: Date = Date()) -> String {
        let ticks: UInt64 = lock.withLock {
            var t = UInt64(date.timeIntervalSince1970 * 10_000_000) &+ gregorianOffset
            if t <= lastTicks { t = lastTicks + 1 }   // same 100 ns or clock went back: stay unique
            lastTicks = t
            return t
        }
        let timeLow = UInt32(truncatingIfNeeded: ticks)
        let timeMid = UInt16(truncatingIfNeeded: ticks >> 32)
        let timeHi = UInt16(truncatingIfNeeded: ticks >> 48) & 0x0FFF | 0x1000   // version 1
        let seq = clockSeq & 0x3FFF | 0x8000                                    // RFC variant
        let nodeHex = node.map { String(format: "%02x", $0) }.joined()
        return String(format: "%08x-%04x-%04x-%04x-", timeLow, timeMid, timeHi, seq) + nodeHex
    }

    /// The moment a v1 id was made, or nil if it isn't a v1 id.
    public static func date(of id: String) -> Date? {
        let hex = id.replacingOccurrences(of: "-", with: "").lowercased()
        let p = Array(hex)
        guard p.count == 32, p[12] == "1",
              let low = UInt64(String(p[0..<8]), radix: 16),
              let mid = UInt64(String(p[8..<12]), radix: 16),
              let hi = UInt64(String(p[13..<16]), radix: 16) else { return nil }
        let ticks = hi << 48 | mid << 32 | low
        guard ticks >= gregorianOffset else { return nil }
        return Date(timeIntervalSince1970: Double(ticks - gregorianOffset) / 10_000_000)
    }
}
