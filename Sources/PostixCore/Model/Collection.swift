import Foundation

/// Scripts attached to a collection, a folder or a request.
public struct Scripts: Codable, Equatable, Sendable {
    public var pre = ""
    public var post = ""
    public init(pre: String = "", post: String = "") { self.pre = pre; self.post = post }
    public var isEmpty: Bool {
        pre.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && post.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// A saved request inside a collection.
public struct SavedRequest: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var spec: RequestSpec
    public var scripts = Scripts()
    /// Saved responses (Postman's Examples).
    public var examples: [ResponseExample] = []
    /// Markdown shown in the collection's documentation.
    public var description = ""
    public init(name: String, spec: RequestSpec, scripts: Scripts = Scripts()) {
        self.name = name; self.spec = spec; self.scripts = scripts
    }

    private enum CodingKeys: String, CodingKey { case id, name, spec, scripts, examples, description }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        spec = try c.decode(RequestSpec.self, forKey: .spec)
        scripts = try c.decodeIfPresent(Scripts.self, forKey: .scripts) ?? Scripts()
        // Files written before examples existed have no key.
        examples = try c.decodeIfPresent([ResponseExample].self, forKey: .examples) ?? []
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(spec, forKey: .spec)
        try c.encode(scripts, forKey: .scripts)
        if !examples.isEmpty { try c.encode(examples, forKey: .examples) }
        if !description.isEmpty { try c.encode(description, forKey: .description) }
    }
}

public struct Folder: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var scripts = Scripts()
    public var items: [CollectionItem] = []
    /// Markdown shown in the collection's documentation.
    public var description = ""
    public init(name: String, scripts: Scripts = Scripts(), items: [CollectionItem] = []) {
        self.name = name; self.scripts = scripts; self.items = items
    }

    private enum CodingKeys: String, CodingKey { case id, name, scripts, items, description }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        scripts = try c.decode(Scripts.self, forKey: .scripts)
        items = try c.decode([CollectionItem].self, forKey: .items)
        // Files written before documentation existed have no key.
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(scripts, forKey: .scripts)
        try c.encode(items, forKey: .items)
        if !description.isEmpty { try c.encode(description, forKey: .description) }
    }
}

public indirect enum CollectionItem: Codable, Equatable, Identifiable, Sendable {
    case folder(Folder)
    case request(SavedRequest)

    public var id: UUID {
        switch self {
        case .folder(let f): return f.id
        case .request(let r): return r.id
        }
    }

    public var name: String {
        switch self {
        case .folder(let f): return f.name
        case .request(let r): return r.name
        }
    }
}

/// Postman's collection: folders of requests, with its own variables and scripts.
public struct RequestCollection: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var variables: [KV] = []
    public var scripts = Scripts()
    public var items: [CollectionItem] = []
    /// Markdown shown at the top of the collection's documentation.
    public var description = ""

    public init(name: String, variables: [KV] = [], scripts: Scripts = Scripts(), items: [CollectionItem] = []) {
        self.name = name; self.variables = variables; self.scripts = scripts; self.items = items
    }

    private enum CodingKeys: String, CodingKey { case id, name, variables, scripts, items, description }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        variables = try c.decode([KV].self, forKey: .variables)
        scripts = try c.decode(Scripts.self, forKey: .scripts)
        items = try c.decode([CollectionItem].self, forKey: .items)
        // Files written before documentation existed have no key.
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(variables, forKey: .variables)
        try c.encode(scripts, forKey: .scripts)
        try c.encode(items, forKey: .items)
        if !description.isEmpty { try c.encode(description, forKey: .description) }
    }

    /// Where a request sits: the folders above it, outermost first.
    public func path(to requestId: UUID) -> (folders: [Folder], request: SavedRequest)? {
        func search(_ items: [CollectionItem], _ trail: [Folder]) -> ([Folder], SavedRequest)? {
            for item in items {
                switch item {
                case .request(let r) where r.id == requestId: return (trail, r)
                case .folder(let f): if let hit = search(f.items, trail + [f]) { return hit }
                default: continue
                }
            }
            return nil
        }
        return search(items, [])
    }

    /// Scripts in the order Postman runs them: collection, then each folder, then the request.
    public func scriptChain(for requestId: UUID) -> [Scripts] {
        guard let p = path(to: requestId) else { return [] }
        return [scripts] + p.folders.map(\.scripts) + [p.request.scripts]
    }

    /// Every request, depth first (the order a collection runner goes through them).
    public var allRequests: [SavedRequest] {
        func walk(_ items: [CollectionItem]) -> [SavedRequest] {
            items.flatMap { item -> [SavedRequest] in
                switch item {
                case .request(let r): return [r]
                case .folder(let f): return walk(f.items)
                }
            }
        }
        return walk(items)
    }

    public var variableValues: [String: String] {
        Dictionary(variables.filter { $0.enabled && !$0.key.isEmpty }.map { ($0.key, $0.value) }, uniquingKeysWith: { _, b in b })
    }
}
