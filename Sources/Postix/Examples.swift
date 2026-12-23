import AppKit
import Combine
import PostixCore
import SwiftUI

// MARK: - Examples in the model (API for other features, e.g. "compare with an example")

extension AppModel {
    /// Examples saved under a request, oldest first.
    func examples(for requestId: UUID) -> [ResponseExample] {
        guard let c = workspace.collection(containing: requestId), case .request(let r)? = c.item(requestId) else { return [] }
        return r.examples
    }

    func example(_ id: UUID) -> ResponseExample? { workspace.example(id)?.example }

    /// Why the tab's response can't be saved as an example; nil when it can.
    func exampleBlocker(_ tabId: UUID) -> String? {
        guard let t = tab(tabId), t.kind == .request else { return "Only requests have examples" }
        guard executions[tabId]?.response != nil else { return "No response yet" }
        guard let s = t.source, workspace.collections.first(where: { $0.id == s.collectionId })?.item(s.requestId) != nil else {
            return "Save the request first"
        }
        return nil
    }

    /// Saves the tab's response under its request. Returns the new example's id.
    @discardableResult
    func saveExample(tabId: UUID, name: String) -> UUID? {
        guard exampleBlocker(tabId) == nil, let t = tab(tabId), let s = t.source,
              let r = executions[tabId]?.response,
              let ci = workspace.collections.firstIndex(where: { $0.id == s.collectionId }) else { return nil }
        let n = name.trimmingCharacters(in: .whitespaces)
        var e = ResponseExample(name: n.isEmpty ? "\(r.status) \(HTTPStatus.reason(r.status))" : n,
                                request: .init(spec: t.spec), status: r.status, headers: r.headers, body: r.body)
        e.durationMs = r.durationMs
        workspace.collections[ci].update(s.requestId) { item in
            guard case .request(var req) = item else { return }
            req.examples.append(e)
            item = .request(req)
        }
        Log.info("examples", "Saved example \"\(e.name)\" (\(e.status), \(r.body.count) bytes\(e.truncated ? ", cut at 1 MB" : ""))")
        return e.id
    }

    /// Renames an example. False when `id` isn't an example.
    @discardableResult
    func renameExample(_ id: UUID, to name: String) -> Bool {
        guard let ci = workspace.collections.firstIndex(where: { $0.request(owningExample: id) != nil }) else { return false }
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return true }
        workspace.collections[ci].updateExample(id) { $0?.name = n }
        return true
    }

    func deleteExample(_ id: UUID) {
        guard let ci = workspace.collections.firstIndex(where: { $0.request(owningExample: id) != nil }) else { return }
        workspace.collections[ci].updateExample(id) { $0 = nil }
        for t in tabs where t.kind == .example(id) { closeTab(t.id) }
        Log.info("examples", "Deleted an example")
    }

    func openExample(_ id: UUID) { open(.example(id)) }

    /// Opens the collection's mock server tab and starts the server.
    func startMockServer(_ collectionId: UUID) {
        guard Feature.mockServer.isOn else { return }
        guard let c = workspace.collections.first(where: { $0.id == collectionId }) else { return }
        MockServers.shared.attach(self)
        let s = MockServers.shared.session(collectionId)
        if !s.running { s.start(c) }
        open(.mock(collectionId))
    }
}

/// What a request tab hands to its response view so the response can be saved as an example.
struct ExampleSaver {
    var blocker: String?
    var save: (String) -> Void
}

extension ResponseView {
    func savesExamples(blocker: String?, save: @escaping (String) -> Void) -> ResponseView {
        var v = self
        v.exampleSaver = Feature.examples.isOn ? ExampleSaver(blocker: blocker, save: save) : nil
        return v
    }
}

// MARK: - Example tab (read-only)

struct ExampleView: View {
    @EnvironmentObject var app: AppModel
    let exampleId: UUID
    @UIState private var showRequest = true

    var body: some View {
        if let hit = app.workspace.example(exampleId) {
            let e = hit.example
            VStack(alignment: .leading, spacing: 0) {
                header(e, request: hit.request, collection: hit.collection)
                    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
                requestBlock(e).padding(.horizontal, 16).padding(.bottom, 10)
                if e.truncated {
                    Label("The body was cut at 1 MB when it was saved.", systemImage: "scissors")
                        .font(.system(size: 11.5)).foregroundStyle(Brand.amber)
                        .padding(.horizontal, 16).padding(.bottom, 8)
                }
                Divider()
                ResponseView(execution: execution(e), running: false)
                    .id(e.id)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
            .background(Palette.page)
        } else {
            Text("Example deleted").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ e: ResponseExample, request r: SavedRequest, collection c: RequestCollection) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "text.bubble.fill").foregroundStyle(Brand.status(e.status)).font(.system(size: 17))
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Text("Example of “\(r.name)” · saved \(e.date.formatted(.dateTime.day().month().year().hour().minute().locale(EN.locale)))")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer()
            Pill(text: "Read-only", color: .secondary)
            Button { app.open(request: r.id, in: c.id) } label: { Label("Open Request", systemImage: "arrow.up.right.square") }
                .help("Open the request this example belongs to")
            Menu {
                Button("Rename") { app.renaming = e.id }
                Button("Delete", role: .destructive) { app.deleteExample(e.id) }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }

    private func requestBlock(_ e: ResponseExample) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(e.request.method)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(Palette.method(e.request.method))
                Text(e.request.url)
                    .font(.system(size: 12.5, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if !e.request.headers.isEmpty || e.request.body?.isEmpty == false {
                    Button(showRequest ? "Hide request" : "Show request") { showRequest.toggle() }
                        .buttonStyle(.link).font(.system(size: 11.5))
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 7).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Palette.border))
            if showRequest && (!e.request.headers.isEmpty || e.request.body?.isEmpty == false) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(e.request.headers.enumerated()), id: \.offset) { _, h in
                        (Text(h.name + ": ").foregroundStyle(Palette.textSecondary) + Text(h.value))
                            .font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    }
                    if let b = e.request.body, !b.isEmpty {
                        Text(b.count > 4000 ? String(b.prefix(4000)) + "…" : b)
                            .font(.system(size: 11.5, design: .monospaced)).lineLimit(8)
                            .padding(.top, e.request.headers.isEmpty ? 0 : 4)
                    }
                }
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The example as an execution, so the normal response viewer (pretty JSON/XML, headers) shows it.
    private func execution(_ e: ResponseExample) -> Execution {
        var ex = Execution()
        ex.id = e.id
        ex.date = e.date
        ex.sent = .init(method: e.request.method, url: e.request.url, headers: e.request.headers, body: e.request.body.map { Data($0.utf8) })
        ex.response = HTTPResponse(status: e.status, headers: e.headers, body: e.bodyData, durationMs: e.durationMs)
        return ex
    }
}

// MARK: - Mock servers

/// Running mock servers, one per collection. They stop when Postix quits.
@MainActor
final class MockServers: ObservableObject {
    static let shared = MockServers()
    @Published private(set) var sessions: [UUID: MockSession] = [:]
    private var watch: AnyCancellable?
    private var quit: NSObjectProtocol?

    private init() {
        quit = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MockServers.shared.stopAll() }
        }
    }

    func session(_ collectionId: UUID) -> MockSession {
        if let s = sessions[collectionId] { return s }
        let s = MockSession(collectionId: collectionId)
        sessions[collectionId] = s
        return s
    }

    func isRunning(_ collectionId: UUID) -> Bool { sessions[collectionId]?.running == true }

    /// New or changed examples reach running servers at once.
    func attach(_ app: AppModel) {
        guard watch == nil else { return }
        watch = app.$workspace.sink { [weak self] ws in
            guard let self else { return }
            for (id, s) in self.sessions where s.running {
                if let c = ws.collections.first(where: { $0.id == id }) { s.update(c) } else { s.stop() }
            }
        }
    }

    func stopAll() { for s in sessions.values { s.stop() } }
}

@MainActor
final class MockSession: ObservableObject {
    let collectionId: UUID
    @Published var port: Int
    @Published private(set) var running = false
    @Published private(set) var error: String?
    /// Newest first; the last 500.
    @Published private(set) var hits: [MockHit] = []
    private var server: MockServer?

    init(collectionId: UUID) {
        self.collectionId = collectionId
        let free = MockServer.freePort(from: 4010)
        port = free
        suggested = free
    }

    /// The port Postix picked itself. If another program takes it before Start, the next free one is used;
    /// a port the user typed is never swapped, its error is shown.
    private var suggested: Int

    var url: String { "http://127.0.0.1:\(port)" }

    func start(_ collection: RequestCollection) {
        stop()
        let s = MockServer(collection: collection)
        s.onHit = { [weak self] hit in
            Task { @MainActor in
                guard let self else { return }
                self.hits.insert(hit, at: 0)
                if self.hits.count > 500 { self.hits.removeLast(self.hits.count - 500) }
            }
        }
        do {
            var attempt = 1
            while true {
                do { try s.start(port: port); break } catch {
                    guard port == suggested, attempt < 10 else { throw error }
                    port = MockServer.freePort(from: port + 1)
                    suggested = port
                    attempt += 1
                }
            }
            server = s
            running = true
            error = nil
        } catch {
            self.error = error.localizedDescription
            running = false
        }
    }

    func update(_ collection: RequestCollection) { server?.update(collection: collection) }

    func stop() {
        server?.stop()
        server = nil
        running = false
    }

    func clearLog() { hits = [] }
}

struct MockServerView: View {
    @EnvironmentObject var app: AppModel
    let collectionId: UUID

    var body: some View {
        MockServerContent(collectionId: collectionId, session: MockServers.shared.session(collectionId))
            .onAppear { MockServers.shared.attach(app) }
    }
}

private struct MockServerContent: View {
    @EnvironmentObject var app: AppModel
    let collectionId: UUID
    @ObservedObject var session: MockSession

    private var collection: RequestCollection? { app.workspace.collections.first { $0.id == collectionId } }

    var body: some View {
        if let c = collection {
            let routes = MockMatcher(collection: c).routes
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "server.rack").foregroundStyle(Brand.accent).font(.system(size: 17))
                    Text("Mock Server · \(c.name)").font(.system(size: 16, weight: .semibold)).lineLimit(1)
                    if session.running { Pill(text: "Running", color: Brand.green) }
                    Spacer()
                }
                controls(c)
                if let e = session.error {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Brand.red)
                }
                Divider()
                HStack(alignment: .top, spacing: 14) {
                    routesList(routes).frame(width: 330)
                    hitLog.frame(maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity)
            }
            .padding(16)
            .background(Palette.page)
        } else {
            Text("Collection deleted").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func controls(_ c: RequestCollection) -> some View {
        HStack(spacing: 10) {
            if session.running {
                HStack(spacing: 6) {
                    Text(session.url).font(.system(size: 13, weight: .medium, design: .monospaced)).textSelection(.enabled)
                    CopyButton(help: "Copy the mock server URL") { session.url }
                }
                .padding(.horizontal, 10).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 6).fill(Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.border))
                Text("Only this computer can reach it. Point {{baseUrl}} here.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { session.stop() } label: { Label("Stop", systemImage: "stop.fill").frame(width: 80) }
                    .buttonStyle(SolidButtonStyle(color: Color(hex: 0x4B5563)))
            } else {
                Text("Port")
                TextField("4010", value: $session.port, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder).frame(width: 80).multilineTextAlignment(.trailing)
                Text("127.0.0.1 only").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { session.start(c) } label: { Label("Start", systemImage: "play.fill").frame(width: 80) }
                    .buttonStyle(SolidButtonStyle())
            }
        }
    }

    private func routesList(_ routes: [MockMatcher.Route]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Routes (\(routes.count))").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textSecondary)
            if routes.isEmpty {
                Text("No examples yet. Send a request from this collection, then choose “Save as Example…” in the response menu (•••).")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(routes.enumerated()), id: \.offset) { _, r in
                        HStack(spacing: 8) {
                            Text(r.method).font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(Palette.method(r.method)).frame(width: 40, alignment: .leading)
                            Text(r.pathText).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text("\(r.example.status)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Brand.status(r.example.status))
                        }
                        .help(r.example.name)
                        .padding(.vertical, 3)
                    }
                }
            }
        }
    }

    private var hitLog: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Requests (\(session.hits.count))").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                Spacer()
                if !session.hits.isEmpty { Button("Clear") { session.clearLog() }.buttonStyle(.link).font(.system(size: 11.5)) }
            }
            if session.hits.isEmpty {
                Text(session.running ? "Waiting for requests to \(session.url)…" : "Start the server to see requests here.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
            } else {
                Table(session.hits) {
                    TableColumn("Time") { h in
                        Text(h.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }.width(min: 60, ideal: 66)
                    TableColumn("Method") { h in
                        Text(h.method).font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundStyle(Palette.method(h.method))
                    }.width(min: 44, ideal: 52)
                    TableColumn("Path") { h in Text(h.path).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle) }
                    TableColumn("Example") { h in
                        Text(h.example ?? "no match").foregroundStyle(h.example == nil ? Brand.red : Palette.text).lineLimit(1)
                    }
                    TableColumn("Status") { h in
                        Text("\(h.status)").font(.system(size: 11.5, weight: .semibold).monospacedDigit()).foregroundStyle(Brand.status(h.status))
                    }.width(min: 44, ideal: 50)
                    TableColumn("Time, ms") { h in Text(String(format: "%.1f", h.durationMs)).monospacedDigit().foregroundStyle(.secondary) }
                        .width(min: 54, ideal: 60)
                }
                .alternatingRowBackgrounds(.disabled)
            }
        }
    }
}
