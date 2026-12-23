import PostixCore
import SwiftUI

/// One Collection Runner: settings, results as they arrive, the summary.
@MainActor
final class RunnerState: ObservableObject {
    @Published var iterations = 1
    @Published var delayMs = 0
    @Published var results: [RunResult] = []
    @Published var summary: RunSummary?
    @Published var running = false
    @Published var selected: RunResult.ID?
    /// Data file (CSV or JSON): one row per iteration, as pm.iterationData and {{column}}.
    @Published var dataRows: [RunDataRow] = []
    @Published var dataFile: String?
    @Published var dataError: String?
    private var task: Task<Void, Never>?

    /// Reads a data file; the iterations follow its row count.
    func loadData(_ url: URL) {
        do {
            let rows = try RunData.load(url)
            dataRows = rows
            dataFile = url.lastPathComponent
            dataError = nil
            iterations = rows.count
            Log.info("runner", "Data file: \(rows.count) rows, \(rows.first?.keys.count ?? 0) columns")
        } catch {
            dataError = error.localizedDescription
        }
    }

    func clearData() { dataRows = []; dataFile = nil; dataError = nil }

    func start(_ plan: RunPlan, transport: HTTPTransport, cookieJar: CookieJar? = nil, done: @escaping (RunSummary) -> Void) {
        stop()
        results = []
        summary = nil
        selected = nil
        running = true
        let runner = CollectionRunner(transport: transport, cookieJar: cookieJar)
        Log.info("runner", "Run \"\(plan.collection.name)\": \(plan.requests.count) requests × \(plan.iterations), delay \(plan.delayMs) ms, environment: \(plan.environment?.name ?? "none")")
        task = Task { [weak self] in
            let s = await runner.run(plan) { r in
                AppModel.log(r.execution, name: r.name)
                Task { @MainActor in self?.results.append(r) }
            }
            await MainActor.run {
                guard let self else { return }
                self.summary = s
                self.running = false
                self.task = nil
                done(s)
            }
        }
    }

    func stop() {
        task?.cancel()
    }
}

struct RunnerView: View {
    @EnvironmentObject var app: AppModel
    let targetId: UUID

    var body: some View {
        RunnerContent(targetId: targetId, state: app.runnerState(for: app.selectedId))
    }
}

private struct RunnerContent: View {
    @EnvironmentObject var app: AppModel
    let targetId: UUID
    @ObservedObject var state: RunnerState
    @ObservedObject private var flags = FeatureFlags.shared

    private var collection: RequestCollection? { app.workspace.collection(containing: targetId) }

    private var plan: RunPlan? {
        guard let c = collection else { return nil }
        return RunPlan(collection: c, folderId: c.id == targetId ? nil : targetId, iterations: state.iterations,
                       delayMs: state.delayMs, environment: app.workspace.activeEnvironment, globals: app.workspace.globalValues,
                       data: Feature.runnerData.isOn ? state.dataRows : [])
    }

    var body: some View {
        if let plan {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "play.circle.fill").foregroundStyle(Brand.accent).font(.system(size: 18))
                    Text("Runner · " + app.title(app.tab(app.selectedId) ?? RequestTab()).replacingOccurrences(of: "Runner · ", with: ""))
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                }
                settings(plan)
                if flags.on(.runnerData) { RunnerDataBar(state: state) }
                if let s = state.summary { summaryTiles(s) } else if state.running { progressTiles(plan) }
                Divider()
                GeometryReader { geo in
                    HStack(spacing: 12) {
                        // Wide enough for all six columns; the response keeps its 400 for all sections.
                        resultsTable.frame(width: max(360, min(max(500, geo.size.width * 0.42), geo.size.width - 412)))
                        detail.frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(16)
        } else {
            Text("Collection deleted").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func settings(_ plan: RunPlan) -> some View {
        HStack(spacing: 10) {
            Text("Iterations")
            TextField("1", value: $state.iterations, format: .number).frame(width: 60).multilineTextAlignment(.trailing)
            Text("Delay, ms")
            TextField("0", value: $state.delayMs, format: .number).frame(width: 70).multilineTextAlignment(.trailing)
            Text("Requests: \(plan.requests.count) · environment: \(app.workspace.activeEnvironment?.name ?? "none")")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            if state.running {
                Button { state.stop() } label: { Label("Stop", systemImage: "stop.fill").frame(width: 80) }
                    .buttonStyle(SolidButtonStyle(color: Color(hex: 0x4B5563)))
            } else {
                Button {
                    state.start(plan, transport: app.transport, cookieJar: Feature.cookieJar.isOn ? app.cookieJar : nil) { app.apply($0) }
                } label: { Label("Run", systemImage: "play.fill").frame(width: 80) }
                .buttonStyle(SolidButtonStyle())
                .disabled(plan.requests.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func progressTiles(_ plan: RunPlan) -> some View {
        let passed = state.results.reduce(0) { $0 + $1.execution.passed }
        let failed = state.results.reduce(0) { $0 + $1.execution.failed }
        return HStack(spacing: 8) {
            StatTile(title: "Done", value: "\(state.results.count) / \(plan.requests.count * max(1, state.iterations))", color: Brand.blue, icon: "paperplane.fill")
            StatTile(title: "Tests ✓", value: "\(passed)", color: Brand.green, icon: "checkmark.seal.fill")
            StatTile(title: "Tests ✗", value: "\(failed)", color: failed > 0 ? Brand.red : .secondary, icon: "exclamationmark.triangle.fill")
            ProgressView().controlSize(.small).padding(.leading, 6)
        }
    }

    private func summaryTiles(_ s: RunSummary) -> some View {
        HStack(spacing: 8) {
            StatTile(title: "Requests", value: "\(s.total)", color: Brand.blue, icon: "paperplane.fill")
            StatTile(title: "Tests ✓", value: "\(s.passed)", color: Brand.green, icon: "checkmark.seal.fill")
            StatTile(title: "Tests ✗", value: "\(s.failed)", color: s.failed > 0 ? Brand.red : .secondary, icon: "exclamationmark.triangle.fill")
            StatTile(title: "Errors", value: "\(s.errors)", color: s.errors > 0 ? Brand.red : .secondary, icon: "xmark.octagon.fill")
            StatTile(title: "Time", value: String(format: "%.1f s", s.durationMs / 1000), color: Brand.teal, icon: "clock.fill")
            if s.cancelled { Pill(text: "Stopped", color: Brand.amber) }
        }
    }

    private var resultsTable: some View {
        Table(state.results, selection: $state.selected) {
            TableColumn("#") { r in Text("\(r.iteration + 1)").monospacedDigit().foregroundStyle(.secondary) }.width(min: 24, ideal: 30)
            TableColumn("Data") { r in
                if let row = RunPlan(collection: RequestCollection(name: ""), data: state.dataRows).row(r.iteration) {
                    Text(row.keys.prefix(3).map { row.values[$0] ?? "" }.joined(separator: " · "))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                } else { Text("—").foregroundStyle(.tertiary) }
            }
            .width(min: 30, ideal: state.dataRows.isEmpty ? 30 : 70, max: 160)
            TableColumn("Request") { r in
                HStack(spacing: 6) {
                    Text(r.execution.sent?.method ?? "").font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Palette.method(r.execution.sent?.method ?? ""))
                    Text(r.name).lineLimit(1)
                }
            }
            .width(min: 80, ideal: 96)
            TableColumn("Status") { r in
                if let s = r.execution.response?.status { Pill(text: "\(s)", color: Brand.status(s)) }
                else if r.execution.skipped { Pill(text: "skip", color: .secondary) }
                else { Pill(text: "ERR", color: Brand.red) }
            }
            .width(min: 50, ideal: 60)
            TableColumn("ms") { r in
                if let ms = r.execution.response?.durationMs {
                    Text(String(format: "%.0f", ms)).monospacedDigit().foregroundStyle(Brand.duration(ms))
                } else { Text("—") }
            }
            .width(min: 40, ideal: 54)
            TableColumn("Tests") { r in
                let total = r.execution.tests.count + (r.execution.scriptError == nil ? 0 : 1)
                if total > 0 {
                    Pill(text: "\(r.execution.passed)/\(total)", color: r.execution.failed == 0 ? Brand.green : Brand.red)
                } else { Text("—").foregroundStyle(.secondary) }
            }
            .width(min: 44, ideal: 56)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let id = state.selected, let r = state.results.first(where: { $0.id == id }) {
            ResponseView(execution: r.execution, running: false).id(r.id).padding(.leading, 8)
        } else {
            Text(state.results.isEmpty ? "Press Run" : "Select a request to see its response and tests")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
