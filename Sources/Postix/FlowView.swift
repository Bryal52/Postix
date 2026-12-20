import PostixCore
import SwiftUI

/// One flow's run: results per step, the flow variables, Next step / Run all / Stop / Reset.
@MainActor
final class FlowSession: ObservableObject {
    let flowId: UUID
    private weak var app: AppModel?
    private let runner: FlowRunner
    private var task: Task<Void, Never>?

    @Published private(set) var results: [UUID: FlowStepResult] = [:]
    @Published private(set) var running = false
    @Published private(set) var values: [String: String] = [:]
    /// The step being sent right now.
    @Published private(set) var current: UUID?
    @Published var selectedStep: UUID?
    /// Request editor section per step.
    @Published var editors: [UUID: EditorTab] = [:]
    @Published var panes: [UUID: ScriptPane] = [:]

    init(flowId: UUID, app: AppModel) {
        self.flowId = flowId
        self.app = app
        runner = FlowRunner(transport: app.transport)
    }

    private var flow: Flow? { app?.workspace.flows.first { $0.id == flowId } }

    /// The step "Next step" would send.
    var nextStepId: UUID? {
        guard let f = flow, !runner.isFinished else { return nil }
        return f.steps[min(runner.nextIndex, f.steps.count)...].first { $0.enabled }?.id
    }

    var isFinished: Bool { runner.isFinished }

    func next() { start(all: false) }
    func runAll() { start(all: true) }

    /// Sends one particular step now (and continues from after it).
    func run(_ stepId: UUID) {
        guard let f = flow, let i = f.steps.firstIndex(where: { $0.id == stepId }) else { return }
        runner.seek(to: i)
        start(all: false)
    }

    func stop() {
        task?.cancel()
        task = nil
        running = false
        current = nil
    }

    func reset() {
        stop()
        runner.reset()
        results = [:]
        values = [:]
        Log.info("flows", "Reset \"\(flow?.name ?? "flow")\"")
    }

    /// A value picked from a response: usable at once, and from now on taken by the step's extract.
    func setValue(_ value: String, for name: String) {
        runner.setValue(value, for: name)
        values = runner.values
    }

    private func start(all: Bool) {
        guard !running, let f = flow, let app else { return }
        running = true
        current = nextStepId
        let env = app.workspace.activeEnvironment
        let globals = app.workspace.globalValues
        let runner = runner
        Log.info("flows", "\(all ? "Run all" : "Next step"): \"\(f.name)\", environment: \(env?.name ?? "none")")
        task = Task { [weak self] in
            if all {
                _ = await runner.runAll(f, environment: env, globals: globals) { r in
                    Task { @MainActor in self?.record(r, f) }
                }
            } else if let r = await runner.next(f, environment: env, globals: globals) {
                self?.record(r, f)
            }
            guard let self else { return }
            self.running = false
            self.current = nil
            self.values = runner.values
            self.task = nil
        }
    }

    private func record(_ r: FlowStepResult, _ f: Flow) {
        results[r.stepId] = r
        values = runner.values
        selectedStep = r.stepId
        current = running ? nextStepId : nil
        app?.flowStepFinished(r, flow: f, runner: runner)
    }
}

// MARK: - The flow tab

struct FlowView: View {
    @EnvironmentObject var app: AppModel
    let flowId: UUID
    @ObservedObject var session: FlowSession
    @UIState private var picking = false
    @UIState private var pick: (path: String, value: String)?
    @UIState private var pickName = ""
    @UIState private var notice: String?
    @UIState private var dropTarget: UUID?

    private var flow: Flow? { app.workspace.flows.first { $0.id == flowId } }

    var body: some View {
        if let flow {
            VStack(spacing: 0) {
                header(flow)
                if !session.values.isEmpty { valuesStrip }
                Rectangle().fill(Palette.border).frame(height: 1)
                HStack(spacing: 0) {
                    stepsColumn(flow)
                        .frame(width: 330)
                        .background(Palette.sidebar)
                    Rectangle().fill(Palette.border).frame(width: 1)
                    detail(flow)
                }
            }
            .sheet(isPresented: $picking) { RequestPicker { id in
                if let s = app.addStep(fromRequest: id, to: flowId) { session.selectedStep = s }
            } }
            .onAppear { if session.selectedStep == nil { session.selectedStep = flow.steps.first?.id } }
        } else {
            Text("Flow deleted").foregroundStyle(Palette.textSecondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Header

    private func header(_ flow: Flow) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Brand.accent)
            TextField("Name", text: Binding(get: { flow.name }, set: { app.renameFlow(flowId, to: $0) }))
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .semibold))
                .frame(maxWidth: 360)
            Text("Environment: \(app.workspace.activeEnvironment?.name ?? "none")")
                .font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary)
            Spacer()
            Button { session.reset() } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
                .buttonStyle(QuietButtonStyle())
                .disabled(session.running || (session.results.isEmpty && session.values.isEmpty))
                .help("Start over: forget results and flow variables")
            if session.running {
                Button { session.stop() } label: { Label("Stop", systemImage: "stop.fill").frame(width: 92) }
                    .buttonStyle(SolidButtonStyle(color: Color(hex: 0x4B5563)))
                    .keyboardShortcut(".", modifiers: .command)
            } else {
                Button { session.runAll() } label: { Label("Run all", systemImage: "forward.fill") }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(session.nextStepId == nil)
                    .help("Send the remaining steps; stops at the first problem")
                Button { session.next() } label: { Label("Next step", systemImage: "play.fill").frame(width: 92) }
                    .buttonStyle(SolidButtonStyle())
                    .disabled(session.nextStepId == nil)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Send the next step and stop (⌘↩)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var valuesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("Flow variables").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                ForEach(session.values.keys.sorted(), id: \.self) { k in
                    HStack(spacing: 4) {
                        Text("{{\(k)}}").foregroundStyle(Brand.accent)
                        Text(session.values[k] ?? "").foregroundStyle(Palette.text).lineLimit(1)
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .padding(.horizontal, 8).frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Palette.surface))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Palette.border))
                    .frame(maxWidth: 320)
                    .help("\(k) = \(session.values[k] ?? "")")
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 10)
    }

    // MARK: Steps

    private func stepsColumn(_ flow: Flow) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(Array(flow.steps.enumerated()), id: \.element.id) { i, step in
                        stepCard(step, number: i + 1, flow: flow)
                    }
                    if flow.steps.isEmpty {
                        VStack(spacing: 8) {
                            Text("No steps yet").foregroundStyle(Palette.textSecondary)
                            Text("Add requests from your collections, then pick values from their responses.")
                                .font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary).multilineTextAlignment(.center)
                        }
                        .padding(.top, 30).padding(.horizontal, 20)
                    }
                }
                .padding(12)
            }
            .dropDestination(for: String.self) { ids, _ in
                guard let id = ids.first.flatMap(UUID.init(uuidString:)), let s = app.addStep(fromRequest: id, to: flowId) else { return false }
                session.selectedStep = s
                return true
            }
            Rectangle().fill(Palette.border).frame(height: 1)
            HStack {
                AddRowButton(title: "Add step") {
                    PopupMenu.show([
                        ("From Collection…", { picking = true }),
                        ("Empty Request", {
                            let s = FlowStep(name: "New Request")
                            app.updateFlow(flowId) { $0.steps.append(s) }
                            session.selectedStep = s.id
                        }),
                    ])
                }
                Spacer()
                Text("or drop a request here").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
            }
            .padding(12)
        }
    }

    private func stepCard(_ step: FlowStep, number: Int, flow: Flow) -> some View {
        let result = session.results[step.id]
        let selected = session.selectedStep == step.id
        let isNext = session.nextStepId == step.id && !session.running
        let isCurrent = session.current == step.id && session.running
        return Button { session.selectedStep = step.id } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ZStack {
                        Circle().fill(isNext || isCurrent ? Brand.accent : Palette.surfaceAlt)
                        if isCurrent { ProgressView().controlSize(.mini).tint(.white) } else {
                            Text("\(number)").font(.system(size: 11, weight: .bold).monospacedDigit())
                                .foregroundStyle(isNext ? .white : Palette.textSecondary)
                        }
                    }
                    .frame(width: 22, height: 22)
                    Text(step.spec.method.count > 4 ? String(step.spec.method.prefix(3)) : step.spec.method)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(Palette.method(step.spec.method))
                    Text(step.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let r = result {
                        if let s = r.execution.response?.status {
                            Pill(text: "\(s)", color: Brand.status(s), size: 10)
                            let ms = r.execution.response?.durationMs ?? 0
                            Text(Brand.durationText(ms)).font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(Brand.duration(ms))
                        } else {
                            Pill(text: r.execution.skipped ? "skip" : "ERR", color: r.execution.skipped ? Palette.textSecondary : Brand.red, size: 10)
                        }
                    } else if isNext {
                        Text("next").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Brand.accent)
                    }
                }
                if let p = result?.problem {
                    Label(p, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11)).foregroundStyle(Brand.red).lineLimit(2)
                }
                if !step.extracts.isEmpty {
                    FlowChips(step: step, result: result) { x in
                        app.updateFlow(flowId) { f in
                            if let i = f.steps.firstIndex(where: { $0.id == step.id }) { f.steps[i].extracts.removeAll { $0.id == x } }
                        }
                    }
                }
                if let src = step.source {
                    Text("from \(src.path)").font(.system(size: 10.5)).foregroundStyle(Palette.textTertiary).lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Palette.selected : Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(dropTarget == step.id ? Brand.accent : (selected ? Brand.accent.opacity(0.5) : Palette.border),
                                                              lineWidth: dropTarget == step.id ? 1.5 : 1))
            .opacity(step.enabled ? 1 : 0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .contextMenu { stepMenu(step, flow: flow) }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first.flatMap(UUID.init(uuidString:)), let at = flow.steps.firstIndex(where: { $0.id == step.id }),
                  let s = app.addStep(fromRequest: id, to: flowId, at: at) else { return false }
            session.selectedStep = s
            return true
        } isTargeted: { dropTarget = $0 ? step.id : (dropTarget == step.id ? nil : dropTarget) }
    }

    @ViewBuilder
    private func stepMenu(_ step: FlowStep, flow: Flow) -> some View {
        let i = flow.steps.firstIndex { $0.id == step.id } ?? 0
        Button("Send This Step") { session.run(step.id) }.disabled(session.running)
        Divider()
        Button(step.enabled ? "Disable" : "Enable") { change(step.id) { $0.enabled.toggle() } }
        Button("Duplicate") {
            app.updateFlow(flowId) { f in
                var c = step; c.id = UUID(); c.name += " Copy"
                f.steps.insert(c, at: i + 1)
            }
        }
        Button("Move Up") { app.updateFlow(flowId) { $0.steps.swapAt(i, i - 1) } }.disabled(i == 0)
        Button("Move Down") { app.updateFlow(flowId) { $0.steps.swapAt(i, i + 1) } }.disabled(i >= flow.steps.count - 1)
        if step.source != nil {
            Button("Update from Collection") { notice = app.updateStepFromCollection(flowId: flowId, stepId: step.id) ?? "Updated from \(step.source!.path)" }
        }
        Divider()
        Button("Delete", role: .destructive) { app.updateFlow(flowId) { $0.steps.removeAll { $0.id == step.id } } }
    }

    private func change(_ stepId: UUID, _ f: (inout FlowStep) -> Void) {
        app.updateFlow(flowId) { flow in
            if let i = flow.steps.firstIndex(where: { $0.id == stepId }) { f(&flow.steps[i]) }
        }
    }

    // MARK: Selected step: editor over response

    @ViewBuilder
    private func detail(_ flow: Flow) -> some View {
        if let id = session.selectedStep, let step = flow.steps.first(where: { $0.id == id }) {
            GeometryReader { geo in
                VStack(spacing: 0) {
                    StepEditor(tab: tabBinding(step), onSend: { session.run(step.id) }, sending: session.running)
                        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
                        .frame(height: max(220, geo.size.height * 0.46))
                    Rectangle().fill(Palette.border).frame(height: 1)
                    VStack(alignment: .leading, spacing: 8) {
                        if let n = notice { noticeBar(n) }
                        if let p = pick { pickBar(p, step: step) }
                        ResponseView(execution: session.results[step.id]?.execution, running: session.current == step.id,
                                     onPick: { path, value in
                                         pick = (path, value)
                                         pickName = Self.suggestName(path)
                                     })
                        .id(session.results[step.id]?.execution.id)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .frame(maxHeight: .infinity)
                }
            }
            .id(step.id)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 30, weight: .light)).foregroundStyle(Brand.accent.opacity(0.6))
                Text(flow.steps.isEmpty ? "Add the first step on the left" : "Select a step").foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func noticeBar(_ text: String) -> some View {
        HStack {
            Image(systemName: "info.circle").foregroundStyle(Brand.accent)
            Text(text).font(.system(size: 12))
            Spacer()
            Button { notice = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(Palette.textSecondary)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(Brand.accent.opacity(0.08)))
    }

    /// "data.token = abc  →  {{token}}  [Save as variable]"
    private func pickBar(_ p: (path: String, value: String), step: FlowStep) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.point.up.left").foregroundStyle(Brand.accent)
            Text(p.path).font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.textSecondary).lineLimit(1)
            Text("=").foregroundStyle(Palette.textTertiary)
            Text(p.value).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220, alignment: .leading)
            Image(systemName: "arrow.right").foregroundStyle(Palette.textTertiary)
            HStack(spacing: 0) {
                Text("{{").foregroundStyle(Palette.textTertiary)
                TextField("name", text: $pickName).textFieldStyle(.plain).frame(width: 120)
                    .onSubmit { if !pickName.trimmingCharacters(in: .whitespaces).isEmpty { savePick(p, step: step) } }
                Text("}}").foregroundStyle(Palette.textTertiary)
            }
            .font(.system(size: 12, design: .monospaced))
            .padding(.horizontal, 8).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Brand.accent.opacity(0.6)))
            Button("Save as variable") { savePick(p, step: step) }
                .buttonStyle(SolidButtonStyle())
                .disabled(pickName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button { pick = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(Palette.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Brand.accent.opacity(0.08)))
    }

    private func savePick(_ p: (path: String, value: String), step: FlowStep) {
        let name = pickName.trimmingCharacters(in: .whitespaces)
        change(step.id) { s in
            s.extracts.removeAll { $0.variable == name }
            s.extracts.append(Extract(variable: name, source: .body(p.path)))
        }
        session.setValue(p.value, for: name)
        Log.info("flows", "Extract {{\(name)}} ← body \(p.path) (step \"\(step.name)\")")
        pick = nil
        notice = "{{\(name)}} is taken from this step's response on every run. Use it in the next steps."
    }

    /// `data.items[0].access_token` → `access_token`.
    static func suggestName(_ path: String) -> String {
        let last = path.split(whereSeparator: { ".[]\"".contains($0) }).last.map(String.init) ?? "value"
        return Int(last) != nil ? "value" : last
    }

    /// The step as a request tab, so the usual request sections can edit it.
    private func tabBinding(_ step: FlowStep) -> Binding<RequestTab> {
        Binding(
            get: {
                var t = RequestTab(id: step.id)
                t.customName = step.name
                t.spec = step.spec
                t.scripts = step.scripts
                t.editor = session.editors[step.id] ?? (step.spec.body.mode != .none ? .body : .params)
                t.scriptPane = session.panes[step.id]
                return t
            },
            set: { t in
                if session.editors[step.id] != t.editor { session.editors[step.id] = t.editor }
                if session.panes[step.id] != t.scriptPane { session.panes[step.id] = t.scriptPane }
                if t.spec != step.spec || t.scripts != step.scripts || t.customName != step.name {
                    change(step.id) { s in
                        s.spec = t.spec
                        s.scripts = t.scripts
                        if let n = t.customName?.trimmingCharacters(in: .whitespaces), !n.isEmpty { s.name = n }
                    }
                }
            })
    }
}

/// "{{token}} ← data.token = T-1" chips on a step card.
private struct FlowChips: View {
    let step: FlowStep
    let result: FlowStepResult?
    let remove: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(step.extracts) { x in
                HStack(spacing: 4) {
                    Text("{{\(x.variable)}}").foregroundStyle(Brand.accent)
                    Text("← \(x.source.title)").foregroundStyle(Palette.textTertiary).lineLimit(1)
                    if let v = result?.extracted[x.variable] {
                        Text("= \(v)").foregroundStyle(Palette.textSecondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 2)
                    Button { remove(x.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(Palette.textTertiary)
                        .help("Stop taking this value")
                }
                .font(.system(size: 10.5, design: .monospaced))
            }
        }
    }
}

/// Method, URL, Send this step, and the request sections, for a flow step.
private struct StepEditor: View {
    @Binding var tab: RequestTab
    let onSend: () -> Void
    let sending: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    Menu {
                        ForEach(RequestSpec.methods, id: \.self) { m in Button(m) { tab.request.method = m } }
                    } label: {
                        Text(tab.request.method)
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .foregroundStyle(Palette.method(tab.request.method))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    Rectangle().fill(Palette.border).frame(width: 1, height: 22)
                    TextField("Enter URL or paste curl", text: urlBinding)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .padding(.horizontal, 10)
                }
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.border))
                Button { onSend() } label: { Label("Send step", systemImage: "paperplane") }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(sending)
                    .help("Send only this step now, with the current flow variables")
            }
            SectionBar(tab: $tab)
            section.frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var section: some View {
        switch tab.editor {
        case .params: ParamsSection(spec: $tab.request)
        case .auth: AuthSection(auth: $tab.request.auth)
        case .headers: KVTable(rows: $tab.request.headers, addTitle: "Add header")
        case .body: BodySection(body_: $tab.request.body, editable: true)
        case .scripts: ScriptsSection(scripts: $tab.scripts, pane_: $tab.scriptPane)
        case .settings: SettingsSection(settings: $tab.request.settings)
        case .docs: EmptyView()
        }
    }

    private var urlBinding: Binding<String> {
        Binding(
            get: { tab.request.url },
            set: { v in
                if RequestSpec.looksLikeCurl(v), let s = try? RequestSpec(pastedCurl: v) { tab.spec = s } else { tab.request.url = v }
            })
    }
}

/// "Add step → From Collection…": every request of every collection.
struct RequestPicker: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let onPick: (UUID) -> Void
    @UIState private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a step from a collection").font(.headline)
            SearchField(text: $search, placeholder: "Search requests")
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(app.workspace.collections) { c in
                        let reqs = c.allRequests.filter { search.isEmpty || $0.name.lowercased().contains(search.lowercased()) || $0.spec.url.lowercased().contains(search.lowercased()) }
                        if !reqs.isEmpty {
                            Text(c.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary).padding(.top, 8)
                            ForEach(reqs) { r in
                                Button { onPick(r.id); dismiss() } label: {
                                    HStack(spacing: 8) {
                                        Text(r.spec.method).font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(Palette.method(r.spec.method)).frame(width: 44, alignment: .leading)
                                        Text(r.name).font(.system(size: 12.5))
                                        Text(r.spec.url).font(.system(size: 11)).foregroundStyle(Palette.textTertiary).lineLimit(1)
                                        Spacer()
                                    }
                                    .padding(.vertical, 5).padding(.horizontal, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .frame(height: 300)
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(16)
        .frame(width: 520)
    }
}

// MARK: - Sidebar list

struct FlowsList: View {
    @EnvironmentObject var app: AppModel
    let search: String
    @UIState private var confirmDelete: UUID?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(app.workspace.flows.filter { search.isEmpty || $0.name.lowercased().contains(search.lowercased()) }) { f in
                    TreeRow(id: f.id, depth: 0, name: f.name, icon: "point.3.connected.trianglepath.dotted",
                            expandable: false, expanded: false, selected: app.tab(app.selectedId)?.kind == .flow(f.id),
                            dropTarget: false, onToggle: {}, onOpen: { app.open(.flow(f.id)) })
                        .contextMenu {
                            Button("Open") { app.open(.flow(f.id)) }
                            Button("Rename") { app.renaming = f.id }
                            Button("Duplicate") { app.duplicateFlow(f.id) }
                            Divider()
                            Button("Delete", role: .destructive) { confirmDelete = f.id }
                        }
                }
                if app.workspace.flows.isEmpty {
                    VStack(spacing: 10) {
                        Text("No flows yet").foregroundStyle(Palette.textSecondary)
                        Text("A flow sends requests one after another and passes values from each response to the next.")
                            .font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary).multilineTextAlignment(.center)
                        Button("Create Flow") { app.newFlow() }
                    }
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 30)
                }
            }
            .padding(.vertical, 6)
        }
        .confirmationDialog("Delete flow?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) { if let id = confirmDelete { app.deleteFlow(id) }; confirmDelete = nil }
        } message: { Text("The flow file is moved to the Trash folder inside Postix's data.") }
    }
}
