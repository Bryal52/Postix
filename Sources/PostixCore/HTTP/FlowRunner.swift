import Foundation

/// What one step of a flow did.
public struct FlowStepResult: Sendable, Identifiable {
    public var id: UUID { stepId }
    public var stepId: UUID
    public var execution: Execution
    /// Values taken from the response by the step's extracts.
    public var extracted: [String: String]
    /// Why "Run all" stopped here, or nil when the step went fine.
    public var problem: String?
}

/// Runs a flow step by step. One variable store lives for the whole run, so `pm.environment.set` and the
/// extracted values carry from step to step; `reset()` starts over.
public final class FlowRunner: @unchecked Sendable {
    public let transport: HTTPTransport
    /// Extracted values and `pm.variables.set` from scripts: the flow's variables (highest priority).
    public private(set) var values: [String: String] = [:]
    /// Index in `flow.steps` of the next step to try.
    public private(set) var nextIndex = 0
    public private(set) var isFinished = false
    /// The environment with what scripts changed in it (nil when the run has none).
    public private(set) var environment: RequestEnvironment?
    public private(set) var globals: [String: String] = [:]
    private var store: VariableStore?

    public init(transport: HTTPTransport = URLSessionTransport()) { self.transport = transport }

    public func reset() {
        values = [:]
        nextIndex = 0
        isFinished = false
        environment = nil
        store = nil
    }

    /// Makes `index` the next step (to run one particular step again).
    public func seek(to index: Int) {
        nextIndex = max(0, index)
        isFinished = false
    }

    /// Sets a flow variable by hand (a value just picked from a response).
    public func setValue(_ value: String, for name: String) { values[name] = value }

    /// Sends the next enabled step; nil when there's none left.
    public func next(_ flow: Flow, environment env: RequestEnvironment?, globals: [String: String]) async -> FlowStepResult? {
        let store = prepare(env, globals)
        while nextIndex < flow.steps.count, !flow.steps[nextIndex].enabled { nextIndex += 1 }
        guard nextIndex < flow.steps.count else { isFinished = true; return nil }
        let step = flow.steps[nextIndex]
        nextIndex += 1

        let runner = RequestRunner(store: store, transport: transport)
        let ex = await runner.run(.init(spec: step.spec, scripts: (environment?.scriptChain ?? []) + [step.scripts],
                                        context: .init(requestName: step.name, environmentName: environment?.name,
                                                       location: [flow.name, step.name]),
                                        locals: values))
        values.merge(ex.locals) { _, new in new }
        if var e = environment { e.update(from: store.all(.environment)); environment = e }
        self.globals = store.all(.globals)

        var extracted: [String: String] = [:]
        var problem: String?
        if let e = ex.error, ex.response == nil {
            problem = e
        } else if ex.skipped {
            problem = nil
        } else if let r = ex.response {
            for x in step.extracts where !x.variable.isEmpty {
                if let v = x.value(in: r) { extracted[x.variable] = v } else if problem == nil {
                    problem = "\(x.variable): not found in the response"
                }
            }
            values.merge(extracted) { _, new in new }
            if problem == nil, r.status >= 400 { problem = "HTTP \(r.status) \(Self.reason(r.status))" }
            if problem == nil, ex.failed > 0 {
                problem = ex.failed == 1 ? "1 test failed" : "\(ex.failed) tests failed"
                if let e = ex.scriptError { problem! += ": \(e)" }
            }
        }
        if nextIndex >= flow.steps.count || !flow.steps[nextIndex...].contains(where: \.enabled) { isFinished = true }
        return FlowStepResult(stepId: step.id, execution: ex, extracted: extracted, problem: problem)
    }

    /// Sends the remaining steps and stops after the first one with a problem. Cancel the Task to stop early.
    public func runAll(_ flow: Flow, environment env: RequestEnvironment?, globals: [String: String],
                       onResult: (@Sendable (FlowStepResult) -> Void)? = nil) async -> [FlowStepResult] {
        var out: [FlowStepResult] = []
        while !Task.isCancelled, let r = await next(flow, environment: env, globals: globals) {
            out.append(r)
            onResult?(r)
            if r.problem != nil { break }
        }
        return out
    }

    private func prepare(_ env: RequestEnvironment?, _ globals: [String: String]) -> VariableStore {
        if let store { return store }
        let s = VariableStore()
        s.replaceAll(.globals, globals)
        if let env { s.replaceAll(.environment, env.dictionary) }
        environment = env
        self.globals = globals
        store = s
        return s
    }

    static func reason(_ code: Int) -> String {
        [400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 409: "Conflict", 422: "Unprocessable Entity",
         429: "Too Many Requests", 500: "Internal Server Error", 502: "Bad Gateway", 503: "Service Unavailable",
         504: "Gateway Timeout"][code] ?? ""
    }
}
