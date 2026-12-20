import AppKit
import PostixCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Model side

extension AppModel {
    /// A new, unsaved gRPC request in its own tab.
    func newGrpcTab() {
        guard Feature.grpc.isOn else { return }
        var t = RequestTab()
        t.spec = Self.grpcSpec()
        t.customName = "New gRPC Request"
        tabs.append(t)
        selectedId = t.id
    }

    /// Adds a gRPC request to a collection or folder and opens it.
    func newGrpcRequest(in collectionId: UUID, folder folderId: UUID?) {
        guard Feature.grpc.isOn else { return }
        guard let ci = workspace.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        let r = SavedRequest(name: "New gRPC Request", spec: Self.grpcSpec())
        workspace.collections[ci].insert(.request(r), into: folderId, at: nil)
        open(request: r.id, in: collectionId)
        renaming = r.id
    }

    static func grpcSpec() -> RequestSpec {
        var s = RequestSpec()
        s.method = "GRPC"
        s.grpc = GrpcSpec()
        return s
    }

    func grpcSession(_ tabId: UUID) -> GrpcSession { GrpcSessions.shared.session(tabId) }
}

/// One per gRPC tab: the loaded types and the current / last call.
@MainActor
final class GrpcSessions {
    static let shared = GrpcSessions()
    private var sessions: [UUID: GrpcSession] = [:]
    func session(_ id: UUID) -> GrpcSession {
        if let s = sessions[id] { return s }
        let s = GrpcSession()
        sessions[id] = s
        return s
    }
}

@MainActor
final class GrpcSession: ObservableObject {
    @Published var schema: ProtoSchema?
    /// Where the schema came from, to know when to load again.
    @Published var schemaKey = ""
    @Published var schemaStatus = ""
    @Published var schemaError: String?
    @Published var loading = false
    @Published var exchange: GrpcExchange?
    @Published var running = false
    /// Open stream (client / bidirectional) waiting for more messages.
    @Published var streamOpen = false
    private var call: GrpcCall?
    private var connection: H2Connection?
    private var method: ProtoMethod?
    private var started = Date()
    /// Tests swap in a fixed identity lookup; the app uses Certificates & Proxy.
    var identity: (String, Int) -> SecIdentity? = { host, port in
        if case .success(let id)? = NetworkConfig.shared.identity(host: host, port: port) { return id }
        return nil
    }

    static func key(_ g: GrpcSpec, url: String) -> String {
        switch g.source {
        case .reflection: return "r|\(url)|\(g.insecure)"
        case .protoFile, .descriptorSet: return "f|\(g.source.rawValue)|\(g.protoPath)|\(g.importPaths.joined(separator: ":"))"
        }
    }

    func target(_ url: String, insecure: Bool) throws -> H2Connection.Target {
        let t = try Grpc.target(url, insecure: insecure)
        if let why = NetworkMode.blockReason(host: t.host) { NetworkMode.blocked(); throw GrpcError.connection(why) }
        return t
    }

    func connect(_ t: H2Connection.Target) async throws -> H2Connection {
        let c = H2Connection(target: t, identity: t.tls ? identity(t.host, t.port) : nil)
        try await c.start()
        return c
    }

    /// Loads the types: from the server (reflection) or from the chosen file.
    func loadSchema(_ g: GrpcSpec, url: String, metadata: [(String, String)]) async {
        loading = true
        schemaError = nil
        defer { loading = false }
        let key = Self.key(g, url: url)
        do {
            let s: ProtoSchema
            if g.source == .reflection {
                let conn = try await connect(try target(url, insecure: g.insecure))
                defer { conn.close() }
                s = try await GrpcReflection.schema(connection: conn, metadata: metadata)
            } else {
                s = try await Task.detached { try g.loadSchema() }.value
            }
            schema = s
            schemaKey = key
            let n = s.methods.count
            schemaStatus = "\(n) method\(n == 1 ? "" : "s") in \(s.services.count) service\(s.services.count == 1 ? "" : "s")"
                + (g.source == .reflection ? " · from server reflection" : " · from \((g.protoPath as NSString).lastPathComponent)")
                + (s.warnings.isEmpty ? "" : " · " + s.warnings.joined(separator: "; "))
            Log.info("grpc", "Loaded \(n) methods (\(g.source.rawValue))")
        } catch {
            schemaError = error.localizedDescription
            schemaStatus = ""
            Log.info("grpc", "Could not load the types (\(g.source.rawValue))")
        }
    }

    /// Starts the call and sends the editor's message(s). Unary and server streaming close our side at once;
    /// client streaming sends every message (split by "---") and closes; bidirectional stays open for more.
    func invoke(_ g: GrpcSpec, url: String, metadata: [(String, String)], messageText: String) async {
        guard !running else { return }
        var ex = GrpcExchange()
        ex.method = g.method
        exchange = ex
        running = true
        started = Date()
        do {
            let t = try target(url, insecure: g.insecure)
            if schema == nil || schemaKey != Self.key(g, url: url) {
                await loadSchema(g, url: url, metadata: metadata)
                if let e = schemaError { throw GrpcError.schema(e) }
            }
            guard let schema else { throw GrpcError.schema("No types loaded") }
            guard !g.method.isEmpty else { throw GrpcError.schema("Choose a method") }
            guard let m = schema.method(g.method) else { throw GrpcError.schema("\(g.method) is not in the loaded types — reload them or choose another method") }
            method = m
            let codec = ProtoJSON(schema: schema)
            let texts = m.clientStreaming ? GrpcSpec.messages(messageText) : [messageText]
            let encoded = try texts.map { try codec.encode(json: $0, as: m.input) }
            let conn = try await connect(t)
            connection = conn
            let c = GrpcCall(connection: conn, path: m.path, metadata: metadata, timeout: g.timeout > 0 ? g.timeout : nil)
            c.onUpdate = { [weak self] u in Task { @MainActor in self?.update(u, codec: codec, output: m.output) } }
            call = c
            try await c.start()
            for (i, d) in encoded.enumerated() {
                try await c.send(d, last: !m.clientStreaming && i == encoded.count - 1)
                exchange?.items.append(.init(outgoing: true, json: texts[i].trimmingCharacters(in: .whitespacesAndNewlines), bytes: d.count))
            }
            if m.clientStreaming {
                if m.serverStreaming { streamOpen = true } else { try await c.closeSend() }
            }
            Log.info("grpc", "Invoked \(m.path) (\(m.kind))")
        } catch {
            exchange?.error = error.localizedDescription
            exchange?.durationMs = Date().timeIntervalSince(started) * 1000
            running = false
            connection?.close()
        }
    }

    /// Bidirectional: one more message on the open stream.
    func sendMore(_ text: String) async {
        guard let call, let m = method, let schema, streamOpen else { return }
        let codec = ProtoJSON(schema: schema)
        do {
            let d = try codec.encode(json: text, as: m.input)
            try await call.send(d, last: false)
            exchange?.items.append(.init(outgoing: true, json: text.trimmingCharacters(in: .whitespacesAndNewlines), bytes: d.count))
        } catch {
            exchange?.error = error.localizedDescription
        }
    }

    func endStream() async {
        guard let call, streamOpen else { return }
        streamOpen = false
        try? await call.closeSend()
    }

    func cancel() {
        call?.cancel()
        streamOpen = false
    }

    private func update(_ u: GrpcCall.Update, codec: ProtoJSON, output: String) {
        switch u {
        case .connected: break
        case .headers(let h): exchange?.headers = h.map { Header($0.0, $0.1) }
        case .message(let d):
            exchange?.items.append(.init(outgoing: false, json: (try? codec.decode(d, as: output)) ?? "<could not read \(d.count) bytes as \(output)>", bytes: d.count))
        case .finished(let s):
            exchange?.statusCode = s.code
            exchange?.statusMessage = s.message
            exchange?.trailers = s.trailers
            exchange?.durationMs = Date().timeIntervalSince(started) * 1000
            running = false
            streamOpen = false
            connection?.close()
            connection = nil
            call = nil
            Log.info("grpc", "\(output.split(separator: ".").last ?? "") call finished: \(s.name)")
        }
    }
}

// MARK: - View

struct GrpcTabView: View {
    @EnvironmentObject var app: AppModel
    @Binding var tab: RequestTab
    @ObservedObject var session: GrpcSession
    @UIState private var pane = Pane.message
    @UIState private var responsePane = ResponsePane.messages
    @AppStorage("requestSplit") private var split = 0.45

    enum Pane: String, CaseIterable { case message = "Message", metadata = "Metadata", schema = "Types", settings = "Settings" }
    enum ResponsePane: String, CaseIterable { case messages = "Messages", headers = "Metadata", trailers = "Trailers" }

    init(tab: Binding<RequestTab>, session: GrpcSession) {
        _tab = tab
        self.session = session
    }

    private var g: Binding<GrpcSpec> {
        Binding(get: { tab.spec.grpc ?? GrpcSpec() }, set: { tab.spec.grpc = $0 })
    }

    var body: some View {
        GeometryReader { geo in
            let total = max(geo.size.height, 1)
            let waiting = session.exchange == nil && !session.running
            let top = waiting ? max(220, total - 120) : min(max(240, total * split), max(240, total - 170))
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(app.title(tab)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                    bar
                    methodRow
                    paneBar
                    paneBody.frame(maxHeight: .infinity)
                }
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
                .frame(height: top)
                Divider().overlay(Palette.border)
                response.frame(maxHeight: .infinity)
            }
        }
    }

    // MARK: Address, Invoke, Save

    private var bar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                Text("gRPC")
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Brand.teal)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Brand.teal.opacity(0.13)))
                    .padding(.horizontal, 10)
                Divider().frame(height: 22)
                Button { toggleTLS() } label: {
                    Image(systemName: isTLS ? "lock.fill" : "lock.open")
                        .foregroundStyle(isTLS ? Brand.green : Palette.textTertiary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help(isTLS ? "TLS on (grpcs://). Click for plaintext." : "Plaintext (h2c). Click for TLS.")
                .padding(.leading, 6)
                TextField("Server address, like localhost:50051 or grpcs://api.example.com", text: g.url)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 8)
                    .onSubmit(invoke)
            }
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.border))

            if session.running {
                Button { session.cancel() } label: { Label("Cancel", systemImage: "stop.fill").frame(width: 76) }
                    .keyboardShortcut(".", modifiers: .command)
                    .buttonStyle(SolidButtonStyle(color: Color(hex: 0x4B5563)))
            } else {
                Button(action: invoke) { Label("Invoke", systemImage: "bolt.fill").frame(width: 76) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(SolidButtonStyle())
                    .help("Invoke (⌘↩)")
            }
            Button { app.save(tab.id) } label: { Label("Save", systemImage: "square.and.arrow.down") }
                .buttonStyle(QuietButtonStyle())
                .keyboardShortcut("s", modifiers: .command)
        }
    }

    private var isTLS: Bool {
        let u = g.wrappedValue.url.lowercased()
        return u.hasPrefix("grpcs://") || u.hasPrefix("https://")
    }

    private func toggleTLS() {
        var u = g.wrappedValue.url
        for p in ["grpcs://", "https://", "grpc://", "http://"] where u.lowercased().hasPrefix(p) { u = String(u.dropFirst(p.count)) }
        g.wrappedValue.url = (isTLS ? "" : "grpcs://") + u
    }

    // MARK: Method

    private var methodRow: some View {
        HStack(spacing: 8) {
            Menu {
                if let s = session.schema, !s.services.isEmpty {
                    ForEach(s.services, id: \.fullName) { svc in
                        Section(svc.fullName) {
                            ForEach(svc.methods) { m in
                                Button("\(m.name)  ·  \(m.kind)") { pick(m) }
                            }
                        }
                    }
                } else {
                    Text(session.loading ? "Loading…" : "Load the types first")
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "function").foregroundStyle(Palette.textSecondary)
                    Text(g.wrappedValue.method.isEmpty ? "Choose a method" : g.wrappedValue.method)
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(g.wrappedValue.method.isEmpty ? Palette.textTertiary : Palette.text)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: 460, alignment: .leading)
            if let m = currentMethod {
                Pill(text: m.kind, color: m.clientStreaming || m.serverStreaming ? Brand.purple : Palette.textSecondary)
            }
            Spacer()
            if session.loading { ProgressView().controlSize(.small) }
            Button(session.schema == nil ? "Load Types" : "Reload Types") { Task { await session.loadSchema(g.wrappedValue, url: resolvedURL, metadata: resolvedMetadata) } }
                .buttonStyle(QuietButtonStyle())
                .disabled(session.loading)
        }
    }

    private var currentMethod: ProtoMethod? { session.schema?.method(g.wrappedValue.method) }

    private func pick(_ m: ProtoMethod) {
        let had = g.wrappedValue.method
        g.wrappedValue.method = m.path
        let msg = g.wrappedValue.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if had != m.path, msg.isEmpty || msg == "{}", let s = session.schema {
            g.wrappedValue.message = ProtoJSON(schema: s).example(m.input)
        }
    }

    // MARK: Request panes

    private var paneBar: some View {
        HStack(spacing: 2) {
            ForEach(Pane.allCases, id: \.self) { p in
                Button { pane = p } label: {
                    HStack(spacing: 4) {
                        Text(p.rawValue)
                        if p == .metadata, !g.wrappedValue.metadata.filter({ $0.enabled && !$0.key.isEmpty }).isEmpty {
                            Text("\(g.wrappedValue.metadata.filter { $0.enabled && !$0.key.isEmpty }.count)").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                        }
                        if p == .schema, session.schemaError != nil { Circle().fill(Brand.red).frame(width: 6, height: 6) }
                    }
                    .font(.system(size: 12, weight: pane == p ? .semibold : .regular))
                    .foregroundStyle(pane == p ? Palette.text : Palette.textSecondary)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .overlay(alignment: .bottom) { if pane == p { Rectangle().fill(Brand.accent).frame(height: 2) } }
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    @ViewBuilder private var paneBody: some View {
        switch pane {
        case .message:
            VStack(alignment: .leading, spacing: 6) {
                CodeEditor(text: g.message, language: .json, lineNumbers: true)
                    .frame(maxHeight: .infinity)
                HStack(spacing: 8) {
                    if let m = currentMethod, m.clientStreaming {
                        Text(m.serverStreaming ? "Bidirectional: Invoke opens the stream and sends these; then send more below." : "Client streaming: separate messages with a line of ---")
                            .font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
                    }
                    Spacer()
                    if session.streamOpen {
                        Button("Send Message") { Task { await session.sendMore(resolve(g.wrappedValue.message)) } }.buttonStyle(QuietButtonStyle())
                        Button("End Stream") { Task { await session.endStream() } }.buttonStyle(QuietButtonStyle())
                    }
                    if let m = currentMethod, let s = session.schema {
                        Button("Example Message") { g.wrappedValue.message = ProtoJSON(schema: s).example(m.input) }
                            .buttonStyle(QuietButtonStyle())
                            .help("Fill in every field of \(m.input) with a sample value")
                    }
                }
            }
        case .metadata:
            KVTable(rows: g.metadata, keyTitle: "Key", valueTitle: "Value", addTitle: "Add metadata")
        case .schema:
            schemaPane
        case .settings:
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Deadline").frame(width: 130, alignment: .leading)
                    TextField("30", value: g.timeout, format: .number).frame(width: 70).textFieldStyle(.roundedBorder)
                    Text("seconds (0 = none)").foregroundStyle(Palette.textTertiary)
                }
                Toggle("Allow a self-signed server certificate (TLS)", isOn: g.insecure).toggleStyle(.checkbox)
                Text("Client certificates (mTLS) come from Settings → Certificates & Proxy. Proxies are not used for gRPC.")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
                Spacer()
            }
            .font(.system(size: 12.5))
        }
    }

    private var schemaPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: g.source) {
                Text("Server reflection").tag(GrpcSpec.Source.reflection)
                Text(".proto file").tag(GrpcSpec.Source.protoFile)
                Text("Descriptor set").tag(GrpcSpec.Source.descriptorSet)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 380)
            if g.wrappedValue.source != .reflection {
                HStack {
                    Text(g.wrappedValue.protoPath.isEmpty ? "No file chosen" : g.wrappedValue.protoPath)
                        .font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(g.wrappedValue.protoPath.isEmpty ? Palette.textTertiary : Palette.text)
                    Spacer()
                    Button("Choose…") { choose() }.buttonStyle(QuietButtonStyle())
                }
                if g.wrappedValue.source == .protoFile {
                    HStack {
                        Text("Import folders: " + (g.wrappedValue.importPaths.isEmpty ? "the file's folder" : g.wrappedValue.importPaths.joined(separator: ", ")))
                            .font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary).lineLimit(2)
                        Spacer()
                        Button("Add Folder…") { addImportFolder() }.buttonStyle(QuietButtonStyle())
                        if !g.wrappedValue.importPaths.isEmpty { Button("Clear") { g.wrappedValue.importPaths = [] }.buttonStyle(QuietButtonStyle()) }
                    }
                }
            } else {
                Text("Postix asks the server which services it has (grpc.reflection v1 / v1alpha).")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
            }
            if let e = session.schemaError {
                Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Brand.red).textSelection(.enabled)
            } else if !session.schemaStatus.isEmpty {
                Label(session.schemaStatus, systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Brand.green)
            }
            Spacer()
        }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = false
        p.allowedContentTypes = g.wrappedValue.source == .protoFile ? [UTType(filenameExtension: "proto") ?? .plainText] : [.data]
        if p.runModal() == .OK, let u = p.url {
            g.wrappedValue.protoPath = u.path
            Task { await session.loadSchema(g.wrappedValue, url: resolvedURL, metadata: resolvedMetadata) }
        }
    }

    private func addImportFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        if p.runModal() == .OK, let u = p.url { g.wrappedValue.importPaths.append(u.path) }
    }

    // MARK: Response

    @ViewBuilder private var response: some View {
        if let ex = session.exchange, NetworkMode.isOfflineBlock(ex.error) {
            OfflinePanel(reason: ex.error ?? "") {
                NetworkModeController.shared.setOnline(true)
                invoke()
            }
        } else if let ex = session.exchange {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    ForEach(ResponsePane.allCases, id: \.self) { p in
                        Button { responsePane = p } label: {
                            Text(p.rawValue + count(p, ex))
                                .font(.system(size: 12, weight: responsePane == p ? .semibold : .regular))
                                .foregroundStyle(responsePane == p ? Palette.text : Palette.textSecondary)
                                .padding(.horizontal, 9).padding(.vertical, 6)
                                .overlay(alignment: .bottom) { if responsePane == p { Rectangle().fill(Brand.accent).frame(height: 2) } }
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    if session.running { ProgressView().controlSize(.small); Text(session.streamOpen ? "Stream open" : "Waiting…").font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary) }
                    if let code = ex.statusCode {
                        Pill(text: code == 0 ? "OK" : "\(code) \(Grpc.statusName(code))", color: code == 0 ? Brand.green : Brand.red)
                    } else if ex.error != nil {
                        Pill(text: "Error", color: Brand.red)
                    }
                    if let ms = ex.durationMs {
                        Text(Brand.durationText(ms)).font(.system(size: 11.5, weight: .semibold).monospacedDigit()).foregroundStyle(Brand.duration(ms))
                    }
                }
                .padding(.horizontal, 14).padding(.top, 8)
                if let e = ex.error {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12.5)).foregroundStyle(Brand.red)
                        .textSelection(.enabled).padding(14)
                } else if let code = ex.statusCode, code != 0, !ex.statusMessage.isEmpty {
                    Text(ex.statusMessage).font(.system(size: 12.5)).foregroundStyle(Brand.red).textSelection(.enabled)
                        .padding(.horizontal, 14).padding(.top, 8)
                }
                switch responsePane {
                case .messages: messages(ex)
                case .headers: headerList(ex.headers, empty: "No metadata in the response headers")
                case .trailers: headerList(ex.trailers, empty: "No trailers")
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "bolt.horizontal").font(.system(size: 26, weight: .light)).foregroundStyle(Palette.textTertiary)
                Text("Choose a method and press Invoke").foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func count(_ p: ResponsePane, _ ex: GrpcExchange) -> String {
        switch p {
        case .messages: return ex.items.isEmpty ? "" : " \(ex.items.count)"
        case .headers: return ex.headers.isEmpty ? "" : " \(ex.headers.count)"
        case .trailers: return ex.trailers.isEmpty ? "" : " \(ex.trailers.count)"
        }
    }

    private func messages(_ ex: GrpcExchange) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(ex.items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: item.outgoing ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                                .foregroundStyle(item.outgoing ? Brand.accent : Brand.green)
                            Text(item.outgoing ? "Sent" : "Received").font(.system(size: 11.5, weight: .semibold))
                            Text(item.date.formatted(.dateTime.hour().minute().second().locale(EN.locale))).font(.system(size: 11).monospacedDigit()).foregroundStyle(Palette.textTertiary)
                            Text(EN.bytes(item.bytes)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Palette.textTertiary)
                            Spacer()
                            CopyButton(help: "Copy message") { item.json }
                        }
                        Text(Syntax.attributed(item.json.count > 200_000 ? String(item.json.prefix(200_000)) + "\n… (cut)" : item.json, .json))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.border))
                }
            }
            .padding(14)
        }
    }

    private func headerList(_ h: [Header], empty: String) -> some View {
        ScrollView {
            if h.isEmpty {
                Text(empty).foregroundStyle(Palette.textTertiary).frame(maxWidth: .infinity).padding(30)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(h.enumerated()), id: \.offset) { _, x in
                        HStack(alignment: .top) {
                            Text(x.name).font(.system(size: 12, weight: .medium, design: .monospaced)).frame(width: 220, alignment: .leading)
                            Text(x.value).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            Spacer()
                        }
                        .padding(.vertical, 6).padding(.horizontal, 14)
                        Divider().overlay(Palette.border)
                    }
                }
            }
        }
    }

    // MARK: Invoke

    private var store: VariableStore { app.variableStore(for: tab) }
    private func resolve(_ s: String) -> String { store.replaceIn(s) }
    private var resolvedURL: String { resolve(g.wrappedValue.url) }
    private var resolvedMetadata: [(String, String)] {
        g.wrappedValue.metadata.filter { $0.enabled && !$0.key.trimmingCharacters(in: .whitespaces).isEmpty }.map { (resolve($0.key), resolve($0.value)) }
    }

    private func invoke() {
        let spec = g.wrappedValue
        let url = resolvedURL, meta = resolvedMetadata, msg = resolve(spec.message)
        Task { await session.invoke(spec, url: url, metadata: meta, messageText: msg) }
    }
}
