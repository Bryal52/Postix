import Foundation

/// What to run: a collection or one of its folders, N times.
public struct RunPlan: Sendable {
    public var collection: RequestCollection
    public var folderId: UUID?
    public var iterations: Int
    public var delayMs: Int
    public var environment: RequestEnvironment?
    public var globals: [String: String]
    /// Data-file rows: iteration i uses row i (the last row once there are more iterations than rows).
    public var data: [RunDataRow]

    public init(collection: RequestCollection, folderId: UUID? = nil, iterations: Int = 1, delayMs: Int = 0,
                environment: RequestEnvironment? = nil, globals: [String: String] = [:], data: [RunDataRow] = []) {
        self.collection = collection; self.folderId = folderId; self.iterations = max(1, iterations)
        self.delayMs = max(0, delayMs); self.environment = environment; self.globals = globals; self.data = data
    }

    /// The data row for an iteration (0-based); nil without a data file.
    public func row(_ iteration: Int) -> RunDataRow? { data.isEmpty ? nil : data[min(iteration, data.count - 1)] }

    /// The requests in run order.
    public var requests: [SavedRequest] {
        guard let folderId else { return collection.allRequests }
        guard case .folder(let f)? = collection.item(folderId) else { return [] }
        return RequestCollection(name: "", items: f.items).allRequests
    }
}

public struct RunResult: Sendable, Identifiable {
    public var id = UUID()
    public var iteration: Int
    public var requestId: UUID
    public var name: String
    public var execution: Execution
}

public struct RunSummary: Sendable, CustomStringConvertible {
    public var total = 0
    public var passed = 0
    public var failed = 0
    /// Requests that got no response (network or script error).
    public var errors = 0
    public var durationMs: Double = 0
    public var cancelled = false
    /// The environment with what scripts changed in it.
    public var environment: RequestEnvironment?
    public var globals: [String: String] = [:]

    public var description: String { "total \(total), passed \(passed), failed \(failed), errors \(errors)" }
}

/// Postman's Collection Runner: requests in order, iteration after iteration, one variable store for the whole run.
/// Cancel the calling Task to stop.
public final class CollectionRunner: @unchecked Sendable {
    public let transport: HTTPTransport
    /// Cookies kept between the run's requests (and the app's other requests); nil = none.
    public var cookieJar: CookieJar?

    public init(transport: HTTPTransport = URLSessionTransport(), cookieJar: CookieJar? = nil) {
        self.transport = transport; self.cookieJar = cookieJar
    }

    public func run(_ plan: RunPlan, onResult: @escaping @Sendable (RunResult) -> Void) async -> RunSummary {
        let store = VariableStore()
        store.replaceAll(.collection, plan.collection.variableValues)
        store.replaceAll(.globals, plan.globals)
        if let env = plan.environment { store.replaceAll(.environment, env.dictionary) }
        let runner = RequestRunner(store: store, transport: transport)
        runner.cookieJar = cookieJar
        let requests = plan.requests
        var summary = RunSummary()
        let started = Date()

        outer: for iteration in 0..<plan.iterations {
            for request in requests {
                if Task.isCancelled { summary.cancelled = true; break outer }
                let chain = (plan.environment?.scriptChain ?? []) + plan.collection.scriptChain(for: request.id)
                let location = [plan.collection.name] + (plan.collection.path(to: request.id)?.folders.map(\.name) ?? []) + [request.name]
                let ex = await runner.run(.init(spec: request.spec, scripts: chain, iteration: iteration, iterationCount: plan.iterations,
                                                context: .init(requestName: request.name, environmentName: plan.environment?.name, location: location,
                                                               iterationData: plan.row(iteration))))
                summary.total += 1
                summary.passed += ex.passed
                summary.failed += ex.failed
                if ex.response == nil && !ex.skipped { summary.errors += 1 }
                onResult(RunResult(iteration: iteration, requestId: request.id, name: request.name, execution: ex))
                if plan.delayMs > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(plan.delayMs) * 1_000_000)
                }
            }
        }
        if Task.isCancelled { summary.cancelled = true }
        summary.durationMs = Date().timeIntervalSince(started) * 1000
        if var env = plan.environment { env.update(from: store.all(.environment)); summary.environment = env }
        summary.globals = store.all(.globals)
        return summary
    }
}
