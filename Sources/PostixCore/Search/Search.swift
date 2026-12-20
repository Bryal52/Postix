import Foundation

/// ⌘K: one search over collections (names, URLs, headers, bodies, scripts), environments (names and
/// variable names — never values), flows, history and the response bodies kept in history.
public enum Search {
    public enum Section: Int, CaseIterable, Sendable, Comparable {
        case requests, collections, environments, flows, history, responses
        public var title: String {
            switch self {
            case .requests: return "Requests"
            case .collections: return "Collections & Folders"
            case .environments: return "Environments"
            case .flows: return "Flows"
            case .history: return "History"
            case .responses: return "Responses"
            }
        }
        public static func < (a: Section, b: Section) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Target: Equatable, Sendable {
        case request(collectionId: UUID, requestId: UUID)
        case collection(UUID)
        case folder(collectionId: UUID, folderId: UUID)
        case environment(UUID)
        case globals
        case flow(UUID)
        case history(UUID)
    }

    public struct Hit: Equatable, Identifiable, Sendable {
        public var id: String
        public var section: Section
        public var title: String
        /// Where it is: "Bank / Payments", or "200 · 12:03".
        public var subtitle: String
        /// The matching text with the match roughly in the middle; nil when the title itself matched.
        public var snippet: String?
        /// Where the match is in `snippet` (or in `title` when there's no snippet), in UTF-16 units.
        public var match: NSRange
        /// Which part matched: "URL", "Body", "Header", "Script"…
        public var field: String
        public var method: String?
        public var target: Target
        /// Lower is better.
        var rank: Int
    }

    /// At most this many hits per section; the window shows "more…" counts from `Result.totals`.
    public static let perSection = 30

    public struct Result: Equatable, Sendable {
        public var hits: [Hit] = []
        public var totals: [Section: Int] = [:]
        public var isEmpty: Bool { hits.isEmpty }
        public init() {}
    }

    public static func run(_ query: String, workspace: Workspace, history: [HistoryItem],
                           cancelled: () -> Bool = { false }) -> Result {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Result() }
        var hits: [Hit] = []

        let needle = q.lowercased()
        let ascii = needle.utf8.allSatisfy { $0 < 0x80 }
        let needleBytes = Array(needle.utf8)
        func find(_ text: String) -> Range<String.Index>? {
            ascii ? asciiFind(needleBytes, in: text) : text.range(of: q, options: [.caseInsensitive, .literal])
        }
        func titleHit(_ section: Section, _ id: String, _ title: String, _ subtitle: String, method: String? = nil,
                      _ target: Target, rank: Int) -> Bool {
            guard let r = find(title) else { return false }
            hits.append(Hit(id: id, section: section, title: title, subtitle: subtitle, snippet: nil,
                            match: NSRange(r, in: title), field: "Name", method: method, target: target,
                            rank: rank + (title.lowercased() == q.lowercased() ? 0 : r.lowerBound == title.startIndex ? 1 : 2)))
            return true
        }
        func textHit(_ section: Section, _ id: String, _ title: String, _ subtitle: String, method: String? = nil,
                     field: String, _ text: String, _ target: Target, rank: Int) -> Bool {
            guard !text.isEmpty, let r = find(text) else { return false }
            let (snip, range) = snippet(text, r)
            hits.append(Hit(id: id, section: section, title: title, subtitle: subtitle, snippet: snip, match: range,
                            field: field, method: method, target: target, rank: rank))
            return true
        }

        for c in workspace.collections {
            if cancelled() { return Result() }
            _ = titleHit(.collections, "c-\(c.id)", c.name, "Collection", .collection(c.id), rank: 0)
            func walk(_ items: [CollectionItem], _ trail: [String]) {
                for item in items {
                    switch item {
                    case .folder(let f):
                        _ = titleHit(.collections, "f-\(f.id)", f.name, (trail).joined(separator: " / "),
                                     .folder(collectionId: c.id, folderId: f.id), rank: 10)
                        walk(f.items, trail + [f.name])
                    case .request(let r):
                        let target = Target.request(collectionId: c.id, requestId: r.id)
                        let where_ = trail.joined(separator: " / "), id = "r-\(r.id)", m = r.spec.method
                        // One hit per request: the best field wins.
                        if titleHit(.requests, id, r.name, where_, method: m, target, rank: 0) { continue }
                        if textHit(.requests, id, r.name, where_, method: m, field: "URL", r.spec.url, target, rank: 10) { continue }
                        let headers = r.spec.headers.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
                        if textHit(.requests, id, r.name, where_, method: m, field: "Header", headers, target, rank: 20) { continue }
                        if textHit(.requests, id, r.name, where_, method: m, field: "Body", bodyText(r.spec.body), target, rank: 30) { continue }
                        _ = textHit(.requests, id, r.name, where_, method: m, field: "Script",
                                    [r.scripts.pre, r.scripts.post].joined(separator: "\n"), target, rank: 40)
                    }
                }
            }
            walk(c.items, [c.name])
        }

        for e in workspace.environments {
            if titleHit(.environments, "e-\(e.id)", e.name, "Environment", .environment(e.id), rank: 0) { continue }
            // Variable names only: values may be secrets.
            _ = textHit(.environments, "e-\(e.id)", e.name, "Environment", field: "Variable",
                        e.values.map(\.key).joined(separator: "\n"), .environment(e.id), rank: 10)
        }
        _ = textHit(.environments, "globals", "Globals", "Globals", field: "Variable",
                    workspace.globals.map(\.key).joined(separator: "\n"), .globals, rank: 10)
        for f in workspace.flows {
            _ = titleHit(.flows, "fl-\(f.id)", f.name, "Flow", .flow(f.id), rank: 0)
        }

        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "d MMM HH:mm"
        for h in history {
            if cancelled() { return Result() }
            let status = h.execution.response.map { "\($0.status)" } ?? (h.execution.error == nil ? "—" : "Error")
            let sub = "\(status) · \(time.string(from: h.execution.date))"
            let m = h.spec.method, target = Target.history(h.id)
            if !titleHit(.history, "h-\(h.id)", h.name, sub, method: m, target, rank: 0) {
                _ = textHit(.history, "h-\(h.id)", h.name, sub, method: m, field: "URL", h.spec.url, target, rank: 10)
            }
            if let body = h.execution.response?.body, !body.isEmpty, body.count <= HistoryItem.bodyLimit,
               let text = String(data: body, encoding: .utf8) {
                _ = textHit(.responses, "hr-\(h.id)", h.name, sub, method: m, field: "Response", text, target, rank: 0)
            }
        }

        // Best first within each section; history keeps its newest-first order among equals.
        let order = Dictionary(uniqueKeysWithValues: hits.enumerated().map { ($1.id, $0) })
        hits.sort { a, b in
            if a.section != b.section { return a.section < b.section }
            if a.rank != b.rank { return a.rank < b.rank }
            return order[a.id]! < order[b.id]!
        }
        var result = Result()
        for s in Section.allCases {
            let inSection = hits.filter { $0.section == s }
            if !inSection.isEmpty { result.totals[s] = inSection.count }
            result.hits += inSection.prefix(perSection)
        }
        return result
    }

    /// Case-insensitive search for an ASCII query, straight over UTF-8 bytes: much faster than Foundation
    /// on big bodies. Non-ASCII bytes never match an ASCII query, so it's exact.
    static func asciiFind(_ needle: [UInt8], in original: String) -> Range<String.Index>? {
        guard let first = needle.first else { return nil }
        var text = original
        let hit: Int? = text.withUTF8 { buf -> Int? in
            let n = buf.count, m = needle.count
            guard m <= n else { return nil }
            @inline(__always) func low(_ c: UInt8) -> UInt8 { c >= 65 && c <= 90 ? c | 0x20 : c }
            var i = 0
            while i <= n - m {
                if low(buf[i]) == first {
                    var j = 1
                    while j < m && low(buf[i + j]) == needle[j] { j += 1 }
                    if j == m { return i }
                }
                i += 1
            }
            return nil
        }
        guard let hit else { return nil }
        let u = original.utf8   // indices of the caller's string, whatever its storage
        let a = u.index(u.startIndex, offsetBy: hit), b = u.index(a, offsetBy: needle.count)
        return a..<b
    }

    static func bodyText(_ b: RequestBody) -> String {
        switch b.mode {
        case .none, .binary: return ""
        case .raw: return b.raw
        case .graphql: return b.graphqlQuery + "\n" + b.graphqlVariables
        case .urlencoded: return b.urlencoded.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        case .formData: return b.form.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        }
    }

    /// About 90 characters around the match, on one line.
    public static func snippet(_ text: String, _ r: Range<String.Index>) -> (String, NSRange) {
        let before = 40, after = 50
        let start = text.index(r.lowerBound, offsetBy: -before, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(r.upperBound, offsetBy: after, limitedBy: text.endIndex) ?? text.endIndex
        let flat: (Substring) -> String = { s in
            s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\r", with: " ")
        }
        let head = (start > text.startIndex ? "…" : "") + flat(text[start..<r.lowerBound])
        let hit = flat(text[r])
        let tail = flat(text[r.upperBound..<end]) + (end < text.endIndex ? "…" : "")
        let s = head + hit + tail
        return (s, NSRange(location: (head as NSString).length, length: (hit as NSString).length))
    }
}
