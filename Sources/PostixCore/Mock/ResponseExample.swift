import Foundation

/// A response saved next to its request (Postman's "Example"): what was asked and what came back.
/// The request part keeps the template as written ({{variables}} unresolved), so no resolved secrets
/// end up in the collection file.
public struct ResponseExample: Codable, Equatable, Identifiable, Sendable {
    public struct Request: Codable, Equatable, Sendable {
        public var method: String
        public var url: String
        public var headers: [Header]
        public var body: String?
        public init(method: String, url: String, headers: [Header] = [], body: String? = nil) {
            self.method = method; self.url = url; self.headers = headers; self.body = body
        }
    }

    /// Bodies bigger than this are cut when an example is saved.
    public static let bodyLimit = 1 << 20

    public var id = UUID()
    public var name: String
    public var date = Date()
    public var request: Request
    public var status: Int
    public var headers: [Header]
    /// UTF-8 text, or base64 when `binary` is set.
    public var body: String
    public var binary = false
    /// The response was longer than `bodyLimit` and was cut.
    public var truncated = false
    /// How long the original response took, if known.
    public var durationMs: Double = 0

    private enum CodingKeys: String, CodingKey { case id, name, date, request, status, headers, body, binary, truncated, durationMs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Example"
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        request = try c.decodeIfPresent(Request.self, forKey: .request) ?? Request(method: "GET", url: "")
        status = try c.decodeIfPresent(Int.self, forKey: .status) ?? 200
        headers = try c.decodeIfPresent([Header].self, forKey: .headers) ?? []
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        binary = try c.decodeIfPresent(Bool.self, forKey: .binary) ?? false
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        durationMs = try c.decodeIfPresent(Double.self, forKey: .durationMs) ?? 0
    }

    public init(name: String, request: Request, status: Int, headers: [Header], body: Data) {
        self.name = name; self.request = request; self.status = status; self.headers = headers
        let cut = body.count > Self.bodyLimit
        let kept = cut ? body.prefix(Self.bodyLimit) : body
        truncated = cut
        if let text = String(data: kept, encoding: .utf8) {
            self.body = text
        } else if cut, let text = Self.utf8Prefix(kept) {
            self.body = text
        } else {
            self.body = kept.base64EncodedString(); binary = true
        }
    }

    /// The body as bytes, exactly as served by the mock server.
    public var bodyData: Data {
        binary ? (Data(base64Encoded: body) ?? Data()) : Data(body.utf8)
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// A cut in the middle of a multi-byte character: drop up to 3 trailing bytes.
    private static func utf8Prefix(_ d: Data) -> String? {
        for drop in 1...3 where d.count > drop {
            if let s = String(data: d.dropLast(drop), encoding: .utf8) { return s }
        }
        return nil
    }
}

extension ResponseExample.Request {
    /// The request as written in the editor: enabled headers, body text for text modes.
    public init(spec: RequestSpec) {
        let headers = spec.headers.filter { $0.enabled && !$0.key.isEmpty }.map { Header($0.key, $0.value) }
        var body: String?
        let b = spec.body
        switch b.mode {
        case .raw: body = b.raw
        case .graphql: body = b.graphqlQuery
        case .urlencoded:
            body = b.urlencoded.filter { $0.enabled && !$0.key.isEmpty }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        case .none, .formData, .binary: body = nil
        }
        self.init(method: spec.method, url: spec.url, headers: headers, body: body)
    }
}

extension RequestCollection {
    /// Every example in the collection with the request it belongs to.
    public var allExamples: [(request: SavedRequest, example: ResponseExample)] {
        allRequests.flatMap { r in r.examples.map { (r, $0) } }
    }

    /// The request that owns an example.
    public func request(owningExample id: UUID) -> SavedRequest? {
        allRequests.first { $0.examples.contains { $0.id == id } }
    }

    /// Changes one example in place. Returns false if it isn't in this collection.
    @discardableResult
    public mutating func updateExample(_ id: UUID, _ change: (inout ResponseExample?) -> Void) -> Bool {
        guard let owner = request(owningExample: id) else { return false }
        update(owner.id) { item in
            guard case .request(var r) = item, let i = r.examples.firstIndex(where: { $0.id == id }) else { return }
            var e: ResponseExample? = r.examples[i]
            change(&e)
            if let e { r.examples[i] = e } else { r.examples.remove(at: i) }
            item = .request(r)
        }
        return true
    }
}

extension Workspace {
    /// The collection holding an example.
    public func collection(containingExample id: UUID) -> RequestCollection? {
        collections.first { $0.request(owningExample: id) != nil }
    }

    public func example(_ id: UUID) -> (collection: RequestCollection, request: SavedRequest, example: ResponseExample)? {
        for c in collections {
            if let r = c.request(owningExample: id), let e = r.examples.first(where: { $0.id == id }) { return (c, r, e) }
        }
        return nil
    }
}
