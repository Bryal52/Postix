import Foundation

/// Where an extracted value comes from.
public enum ExtractSource: Codable, Equatable, Hashable, Sendable {
    /// A JSON path into the response body, e.g. `data.items[0].id`.
    case body(String)
    /// A response header (any letter case).
    case header(String)
    /// The HTTP status code.
    case status

    public var title: String {
        switch self {
        case .body(let p): return "body \(p)"
        case .header(let h): return "header \(h)"
        case .status: return "status"
        }
    }
}

/// "Take this from the response and call it {{variable}}" — applied after every run of its step.
public struct Extract: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var variable: String
    public var source: ExtractSource
    public init(variable: String, source: ExtractSource) { self.variable = variable; self.source = source }

    /// The value in a response, or nil when it isn't there.
    public func value(in response: HTTPResponse) -> String? {
        switch source {
        case .status: return String(response.status)
        case .header(let name): return response.header(name)
        case .body(let path): return JSONPath.value(path, in: response.body)
        }
    }
}

/// Where a step was copied from.
public struct FlowSource: Codable, Equatable, Sendable {
    public var collectionId: UUID
    public var requestId: UUID
    /// "Bank / Payments / Pay", as it was when copied.
    public var path: String
    public init(collectionId: UUID, requestId: UUID, path: String) {
        self.collectionId = collectionId; self.requestId = requestId; self.path = path
    }
}

/// One step of a flow: its own copy of a request, plus what to take from its response.
public struct FlowStep: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var enabled = true
    public var spec: RequestSpec
    public var scripts: Scripts
    public var source: FlowSource?
    public var extracts: [Extract]

    public init(name: String, spec: RequestSpec = RequestSpec(), scripts: Scripts = Scripts(), source: FlowSource? = nil,
                extracts: [Extract] = []) {
        self.name = name; self.spec = spec; self.scripts = scripts; self.source = source; self.extracts = extracts
    }
}

/// Requests sent one after another, each able to use values taken from the earlier responses.
public struct Flow: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var steps: [FlowStep]

    public init(name: String, steps: [FlowStep] = []) { self.name = name; self.steps = steps }

    /// A step copied from a collection request (the collection is never changed from a flow).
    public static func step(from request: SavedRequest, in collection: RequestCollection) -> FlowStep {
        let folders = collection.path(to: request.id)?.folders.map(\.name) ?? []
        let path = ([collection.name] + folders + [request.name]).joined(separator: " / ")
        return FlowStep(name: request.name, spec: request.spec, scripts: request.scripts,
                        source: FlowSource(collectionId: collection.id, requestId: request.id, path: path))
    }
}
