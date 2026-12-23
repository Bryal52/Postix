import AppKit
import PostixCore
import SwiftUI

// MARK: - URL bar: method, URL (paste a curl here), Send, Save

struct URLBar: View {
    @EnvironmentObject var app: AppModel
    @Binding var tab: RequestTab
    let onImport: (String) -> Void
    @UIState private var showImport = false
    @UIState private var showCode = false
    @UIState private var importText = ""

    private var running: Bool { app.runningTabs.contains(tab.id) }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                Menu {
                    ForEach(RequestSpec.methods, id: \.self) { m in
                        Button(m) { tab.request.method = m }
                    }
                } label: {
                    Text(tab.request.method)
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Palette.method(tab.request.method))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Palette.method(tab.request.method).opacity(0.13)))
                        .frame(width: 78, alignment: .leading)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 10)
                Divider().frame(height: 22)
                TextField("Enter URL or paste curl", text: urlBinding)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 10)
                    .onSubmit { app.send(tab.id) }
                CopyButton(help: "Copy URL") { tab.request.url }
                    .padding(.trailing, 4)
                    .opacity(tab.request.url.isEmpty ? 0 : 1)
            }
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.border, lineWidth: 1))

            if running {
                Button { app.cancel(tab.id) } label: { Label("Cancel", systemImage: "stop.fill").frame(width: 76) }
                    .keyboardShortcut(".", modifiers: .command)
                    .buttonStyle(SolidButtonStyle(color: Color(hex: 0x4B5563)))
            } else {
                Button { app.send(tab.id) } label: { Label("Send", systemImage: "paperplane.fill").frame(width: 76) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(SolidButtonStyle())
                    .help("Send (⌘↩)")
            }
            Button { app.save(tab.id) } label: {
                Label("Save", systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon)
            }
            .buttonStyle(QuietButtonStyle())
            .keyboardShortcut("s", modifiers: .command)
            .help(tab.source == nil ? "Save to a collection (⌘S)" : "Save changes (⌘S)")
            Button {
                PopupMenu.show((Feature.generateCode.isOn ? [("Generate Code…", { showCode = true })] : []) + [
                    ("Copy as cURL", {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(tab.request.curlString(), forType: .string)
                    }),
                    ("Import cURL…", { importText = ""; showImport = true }),
                ])
            } label: {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Brand.accent)
            }
            .buttonStyle(QuietButtonStyle(square: true))
            .help("Code: the request in Java, Python, JS, Go, C#, Swift… or as cURL")
        }
        .sheet(isPresented: $showCode) { CodeSnippetSheet(tab: tab) }
        .sheet(isPresented: $showImport) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Paste curl").font(.headline)
                CodeEditor(text: $importText, placeholder: "curl 'https://…' -H '…' --data-raw '…'", language: .shell)
                    .frame(width: 640, height: 300)
                HStack {
                    Spacer()
                    Button("Cancel") { showImport = false }.keyboardShortcut(.cancelAction)
                    Button("Import") { onImport(importText); showImport = false }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!RequestSpec.looksLikeCurl(importText))
                }
            }
            .padding(16)
        }
    }

    /// Typing edits the URL; pasting a whole curl command fills every field (as Postman does).
    private var urlBinding: Binding<String> {
        Binding(
            get: { tab.request.url },
            set: { v in
                if RequestSpec.looksLikeCurl(v) { onImport(v) } else { tab.request.url = v }
            })
    }
}

// MARK: - Section bar (Params · Authorization · Headers · Body · Scripts · Settings)

struct SectionBar: View {
    @EnvironmentObject var app: AppModel
    @Binding var tab: RequestTab
    /// Request tabs show Docs; flow steps don't.
    var docs = false
    @ObservedObject private var flags = FeatureFlags.shared

    var body: some View {
        HStack(spacing: 2) {
            ForEach(EditorTab.allCases.filter { ($0 != .docs || (docs && flags.on(.docs))) && ($0 != .scripts || flags.on(.scripts)) }) { t in
                Button { tab.editor = t } label: {
                    HStack(spacing: 4) {
                        Text(t.rawValue)
                        if let badge = badge(t) {
                            Text(badge).font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Brand.accent)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(Brand.accent.opacity(0.13)))
                        }
                        if dot(t) { Circle().fill(Brand.green).frame(width: 6, height: 6) }
                    }
                    .font(.system(size: 12, weight: tab.editor == t ? .semibold : .regular))
                    .foregroundStyle(tab.editor == t ? Color.primary : Color.secondary)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .overlay(alignment: .bottom) {
                        if tab.editor == t { Capsule().fill(Brand.accent).frame(height: 2.5).padding(.horizontal, 6) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 8)
            CopyButton(help: copyHelp) { copyText }
        }
    }

    /// The copy button copies the open section; sections without text of their own copy the request as cURL.
    private var copyHelp: String {
        switch tab.editor {
        case .params: return "Copy params"
        case .headers: return "Copy headers"
        case .body: return "Copy body"
        default: return "Copy request as cURL"
        }
    }

    private var copyText: String {
        let r = tab.request
        switch tab.editor {
        case .params: return CopyText.pairs(r.params, separator: "=")
        case .headers: return CopyText.pairs(r.headers)
        case .body: return CopyText.body(r.body)
        default: return r.curlString()
        }
    }

    private func badge(_ t: EditorTab) -> String? {
        let r = tab.request
        switch t {
        case .params: let n = r.params.count; return n > 0 ? "\(n)" : nil
        case .headers: let n = r.headers.filter(\.enabled).count; return n > 0 ? "\(n)" : nil
        default: return nil
        }
    }

    private func dot(_ t: EditorTab) -> Bool {
        func used(_ s: String) -> Bool { !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        switch t {
        case .body: return tab.request.body.mode != .none
        case .auth: return tab.request.auth.type != .none
        case .scripts: return used(tab.scripts.pre) || used(tab.scripts.post)
        case .docs: return tab.source.map { used(app.requestDescription($0.requestId) ?? "") } ?? false
        default: return false
        }
    }
}

// MARK: - Headers: the table plus what goes out on its own (Postman's hidden headers)

struct HeadersSection: View {
    @Binding var spec: RequestSpec
    @AppStorage("showAutoHeaders") private var showAuto = false

    var body: some View {
        let auto = spec.autoHeaders()
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { showAuto.toggle() } label: {
                    Label(showAuto ? "Hide auto headers" : "\(auto.count) auto headers",
                          systemImage: showAuto ? "eye.slash" : "eye")
                }
                .buttonStyle(QuietButtonStyle())
                .help("Headers added on Send by Authorization, Body and macOS")
                Text("added on Send, not editable here").font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
                Spacer()
            }
            if showAuto {
                GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(auto.enumerated()), id: \.offset) { i, h in
                            HStack(spacing: 0) {
                                Image(systemName: "lock").font(.system(size: 9)).foregroundStyle(.tertiary).frame(width: 34)
                                Text(h.name).padding(.horizontal, 10).frame(width: KVTable.keyWidth(geo.size.width) + 1, alignment: .leading)
                                Text(h.value).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10)
                            }
                            .frame(height: 24)
                            if i < auto.count - 1 { Rectangle().fill(Palette.border).frame(height: 1) }
                        }
                    }
                }
                }
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(height: min(CGFloat(auto.count) * 25, 150))
                .background(Palette.surfaceAlt)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Palette.border))
            }
            KVTable(rows: $spec.headers, addTitle: "Add header")
        }
    }
}

// MARK: - Key/value table (Postman-style grid)

struct KVTable: View {
    @Binding var rows: [KV]
    var keyTitle = "Key"
    var valueTitle = "Value"
    var allowFiles = false
    var addTitle = "Add"
    @UIState private var hovered: UUID?
    @UIState private var live = LiveRows<KV>()

    private let rowHeight: CGFloat = 30
    private let line = Palette.border

    var body: some View {
        let _ = live.rows = $rows
        GeometryReader { geo in
            let keyWidth = KVTable.keyWidth(geo.size.width)
            VStack(spacing: 0) {
                // Header
                HStack(spacing: 0) {
                    Color.clear.frame(width: 34)
                    cellDivider
                    Text(keyTitle).padding(.horizontal, 10).frame(width: keyWidth, alignment: .leading)
                    cellDivider
                    if allowFiles {
                        Text("Type").padding(.horizontal, 8).frame(width: 74, alignment: .leading)
                        cellDivider
                    }
                    Text(valueTitle).padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(width: 30)
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(height: 26)
                .background(Palette.surfaceAlt)
                Rectangle().fill(line).frame(height: 1)

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            KVRow(row: live.binding(row), shown: row, keyTitle: keyTitle, valueTitle: valueTitle, allowFiles: allowFiles,
                                  keyWidth: keyWidth, hovered: hovered == row.id,
                                  onHover: { hovered = $0 ? row.id : (hovered == row.id ? nil : hovered) },
                                  onDelete: { live.rows.wrappedValue.removeAll { $0.id == row.id } })
                                .equatable()
                            Rectangle().fill(line).frame(height: 1)
                        }
                        HStack {
                            AddRowButton(title: addTitle) { rows.append(KV()) }
                            Spacer()
                        }
                        .padding(.leading, 10)
                        .frame(height: rowHeight + 8)
                    }
                }
            }
            .background(Palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(line))
        }
    }

    private var cellDivider: some View { Rectangle().fill(line).frame(width: 1) }

    static func keyWidth(_ total: CGFloat) -> CGFloat { max(160, min(340, total * 0.32)) }
}

/// One row of the key/value table. Equatable by what it shows, so SwiftUI rebuilds only rows that changed.
struct KVRow: View, Equatable {
    @Binding var row: KV
    /// The row as it was when this view was built (`row` always reads the newest value).
    let shown: KV
    let keyTitle: String
    let valueTitle: String
    let allowFiles: Bool
    let keyWidth: CGFloat
    let hovered: Bool
    let onHover: (Bool) -> Void
    let onDelete: () -> Void
    /// How many rows were built so far (window check).
    static var built = 0

    nonisolated static func == (a: KVRow, b: KVRow) -> Bool {
        MainActor.assumeIsolated {
            a.shown == b.shown && a.keyTitle == b.keyTitle && a.valueTitle == b.valueTitle && a.allowFiles == b.allowFiles
                && a.keyWidth == b.keyWidth && a.hovered == b.hovered
        }
    }

    private var cellDivider: some View { Rectangle().fill(Palette.border).frame(width: 1) }

    var body: some View {
        let r = shown
        let _ = { KVRow.built += 1 }()
        HStack(spacing: 0) {
            Toggle("", isOn: $row.enabled).labelsHidden().toggleStyle(.checkbox)
                .frame(width: 34)
            cellDivider
            TextField(keyTitle, text: $row.key)
                .padding(.horizontal, 10)
                .frame(width: keyWidth, alignment: .leading)
            cellDivider
            if allowFiles {
                Picker("", selection: $row.isFile) {
                    Text("Text").tag(false)
                    Text("File").tag(true)
                }
                .labelsHidden().pickerStyle(.menu).buttonStyle(.borderless)
                .padding(.horizontal, 6)
                .frame(width: 74)
                cellDivider
            }
            HStack(spacing: 6) {
                TextField(r.isFile ? "file path" : valueTitle, text: $row.value)
                if r.isFile {
                    Button("Choose…") { if let p = pickFile() { row.value = p } }
                        .buttonStyle(.borderless).foregroundStyle(Brand.accent)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Made only for the row under the pointer: a button with a tooltip per row is slow.
            if hovered {
                Button(action: onDelete) { Image(systemName: "trash").font(.system(size: 11)) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .frame(width: 30)
                    .help("Delete row")
            } else {
                Color.clear.frame(width: 30)
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 12.5, design: .monospaced))
        .frame(height: 30)
        .foregroundStyle(r.enabled ? Color.primary : Color.secondary)
        .background(hovered ? Palette.hover : Color.clear)
        .onHover(perform: onHover)
    }
}

func pickFile() -> String? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    return panel.runModal() == .OK ? panel.url?.path : nil
}

// MARK: - Sections

struct AuthSection: View {
    @Binding var auth: RequestAuth
    @ObservedObject private var flags = FeatureFlags.shared

    var body: some View {
        // Scrolls: OAuth 2.0 is taller than the request pane once a response takes half the window.
        ScrollView(.vertical) { form }.scrollBounceBehavior(.basedOnSize)
    }

    private var form: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Auth Type").font(.caption).foregroundStyle(.secondary)
                Picker("", selection: $auth.type) {
                    // Switched-off types are hidden, except the one this request already uses (it shows a note below).
                    ForEach(AuthType.allCases.filter { t in t == auth.type || Feature.forAuth(t).map { flags.on($0) } ?? true }, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(width: 170)
                if let why = Feature.authRefusal(auth.type) {
                    Text(why).font(.caption).foregroundStyle(Brand.amber).frame(width: 170, alignment: .leading)
                }
                Text("Values can use variables: {{token}}").font(.caption).foregroundStyle(.secondary)
                    .frame(width: 170, alignment: .leading)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                switch auth.type {
                case .none:
                    Text("This request does not use any authorization.").foregroundStyle(.secondary)
                case .bearer:
                    field("Token", $auth.token)
                case .basic:
                    field("Username", $auth.username)
                    field("Password", $auth.password)
                case .apiKey:
                    field("Key", $auth.apiKey)
                    field("Value", $auth.apiValue)
                    HStack {
                        Text("Add to").frame(width: 80, alignment: .leading)
                        Picker("", selection: $auth.apiInHeader) {
                            Text("Header").tag(true)
                            Text("Query Params").tag(false)
                        }
                        .labelsHidden().frame(width: 160)
                    }
                case .digest:
                    field("Username", $auth.username)
                    field("Password", $auth.password)
                    Text("Postix answers the server's Digest challenge (MD5, SHA-256) by itself.").font(.caption).foregroundStyle(.secondary)
                case .awsV4:
                    field("Access Key", $auth.awsAccessKey)
                    field("Secret Key", $auth.awsSecretKey)
                    field("Region", $auth.awsRegion)
                    field("Service", $auth.awsService)
                    field("Session Token", $auth.awsSessionToken)
                    Text("Signed on Send (Signature Version 4), after {{variables}} are filled.").font(.caption).foregroundStyle(.secondary)
                case .oauth2:
                    OAuth2Fields(auth: $auth)
                case .jwt:
                    JWTFields(auth: $auth)
                case .ntlm:
                    NTLMFields(auth: $auth)
                }
            }
            Spacer()
        }
        .padding(.top, 6)
    }

    private func field(_ title: String, _ value: Binding<String>) -> some View {
        HStack {
            Text(title).frame(width: 96, alignment: .leading)
            TextField(title, text: value)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
        }
    }
}

/// OAuth 2.0: how to get the token, and the token Postix holds now.
struct OAuth2Fields: View {
    @Binding var auth: RequestAuth
    @EnvironmentObject var app: AppModel
    @State private var busy = false
    @State private var message: (text: String, ok: Bool)?
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            tokenRow
            Divider().padding(.vertical, 2)
            HStack {
                Text("Grant Type").frame(width: 96, alignment: .leading)
                Picker("", selection: $auth.oauthGrant) {
                    ForEach(OAuthGrant.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(width: 220)
            }
            if auth.oauthGrant == .authorizationCode {
                field("Auth URL", $auth.oauthAuthURL, "https://id.example.com/authorize")
                field("Callback URL", $auth.oauthCallbackURL, OAuth2.defaultCallback)
            }
            field("Token URL", $auth.oauthTokenURL, "https://id.example.com/token")
            field("Client ID", $auth.oauthClientId, "{{clientId}}")
            field("Client Secret", $auth.oauthClientSecret, auth.oauthGrant == .authorizationCode && auth.oauthPKCE ? "optional with PKCE" : "{{clientSecret}}")
            if auth.oauthGrant == .password {
                field("Username", $auth.username, "")
                field("Password", $auth.password, "")
            }
            field("Scope", $auth.oauthScope, "read write")
            HStack(spacing: 14) {
                Text("Client Auth").frame(width: 96, alignment: .leading)
                Picker("", selection: $auth.oauthClientAuthHeader) {
                    Text("Basic Auth header").tag(true)
                    Text("In the body").tag(false)
                }
                .labelsHidden().frame(width: 170)
            }
            field("Header Prefix", $auth.oauthHeaderPrefix, "Bearer")
            HStack(spacing: 16) {
                Spacer().frame(width: 96)
                if auth.oauthGrant == .authorizationCode { Toggle("PKCE", isOn: $auth.oauthPKCE).help("Proof Key for Code Exchange (S256): recommended") }
                Toggle("Renew by itself on Send", isOn: $auth.oauthAutoRefresh)
                    .help("With a refresh token, or for client credentials / password: get a fresh token when it's missing or expired")
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 12))
        }
        .onChange(of: auth.oauthGrant) { message = nil }   // the last result belongs to the other grant's token
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder private var tokenRow: some View {
        let token = app.oauthToken(auth)
        HStack(spacing: 10) {
            Image(systemName: token == nil ? "key" : token!.isExpired(margin: 0) ? "clock.badge.exclamationmark" : "checkmark.seal.fill")
                .foregroundStyle(token == nil ? Palette.textSecondary : token!.isExpired(margin: 0) ? Brand.amber : Brand.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(status(token)).font(.system(size: 12, weight: .medium))
                if let m = message { Text(m.text).font(.caption).foregroundStyle(m.ok ? Brand.green : Brand.red).lineLimit(2).textSelection(.enabled) }
                else { Text("Kept apart from the collection, encrypted with the key in your Keychain.").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            if busy {
                ProgressView().controlSize(.small)
                Button("Cancel") { task?.cancel() }
            } else {
                if token != nil { Button("Clear") { app.clearOAuthToken(auth); message = nil }.help("Forget the token Postix holds") }
                Button { getToken() } label: { Label("Get New Access Token", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(.borderedProminent).tint(Brand.accent)
            }
        }
    }

    private func status(_ t: OAuthToken?) -> String {
        guard let t else { return "No token yet" }
        let tail = "…" + t.accessToken.suffix(6)
        guard let e = t.expiresAt else { return "Token \(tail)" }
        let left = e.timeIntervalSinceNow
        if left <= 0 { return "Token \(tail) expired" + (t.refreshToken != nil && auth.oauthAutoRefresh ? " · renews on Send" : "") }
        let mins = Int(left / 60)
        return "Token \(tail) · expires in " + (mins >= 120 ? "\(mins / 60) h" : mins >= 1 ? "\(mins) min" : "\(Int(left)) s")
    }

    private func getToken() {
        busy = true; message = nil
        let a = auth
        task = Task { @MainActor in
            do {
                let t = try await app.getNewAccessToken(a)
                message = ("Got a new token" + (t.expiresAt.map { " (valid for \(Int($0.timeIntervalSinceNow / 60)) min)" } ?? ""), true)
            } catch is CancellationError {
                message = ("Cancelled", false)
            } catch {
                message = (error.localizedDescription, false)
                Log.error("oauth", "Get New Access Token failed: \(error.localizedDescription)")
            }
            busy = false
        }
    }

    private func field(_ title: String, _ value: Binding<String>, _ placeholder: String) -> some View {
        HStack {
            Text(title).frame(width: 96, alignment: .leading)
            TextField(placeholder, text: value)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
        }
    }
}

struct BodySection: View {
    @Binding var body_: RequestBody
    var editable: Bool
    /// What the last Fix changed, shown for a few seconds.
    @UIState private var fixReport: [String]?

    private var isJSON: Bool { body_.mode == .raw && body_.language == .json }
    private var issue: JSONIssue? { isJSON ? JSONDoctor.check(body_.raw) : nil }

    /// Green "JSON ✓", red "Line 7: …", or what Fix just repaired.
    @ViewBuilder
    private var jsonStatus: some View {
        if let report = fixReport {
            Pill(text: report.isEmpty ? "✓ Nothing to fix" : "✓ Fixed: \(report.count)", color: Brand.green)
                .help(report.joined(separator: "\n"))
                .transition(.opacity)
        } else if let i = issue {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text("Line \(i.line): \(i.message)").lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Brand.red)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Brand.red.opacity(0.12)))
            .frame(maxWidth: 360, alignment: .trailing)
            .help("Line \(i.line): \(i.message)")
        } else if !body_.raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Pill(text: "✓ JSON", color: Brand.green)
        }
    }

    private func fix() {
        guard let result = JSONDoctor.fix(body_.raw) else { return }
        body_.raw = result.text
        withAnimation { fixReport = result.changes }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { withAnimation { fixReport = nil } }
    }

    @ViewBuilder
    private var languageMenu: some View {
        if body_.mode == .raw {
            Menu(body_.language.title) {
                ForEach(RawLanguage.allCases, id: \.self) { l in Button(l.title) { body_.language = l } }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .foregroundStyle(Brand.accent)
        }
    }

    @ViewBuilder
    private var jsonTools: some View {
        if isJSON {
            HStack(spacing: 10) {
                jsonStatus
                Button { fix() } label: { Label("Fix", systemImage: "wand.and.stars") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(issue == nil ? Palette.textSecondary : Brand.accent)
                    .disabled(issue == nil || !editable)
                    .help("Fix syntax: brackets, commas, quotes, comments")
                Button("Beautify") { body_.raw = JSONFormat.pretty(body_.raw) }
                    .buttonStyle(.borderless)
                    .disabled(issue != nil || !editable)
                    .help(issue != nil ? "Fix the error first (Fix)" : "Format JSON")
            }
            .fixedSize()
        } else if body_.mode == .raw && body_.language == .xml {
            Button("Beautify") { if let p = XMLFormat.pretty(body_.raw) { body_.raw = p } }
                .buttonStyle(.borderless)
                .disabled(!editable || XMLFormat.pretty(body_.raw) == nil)
                .help(XMLFormat.pretty(body_.raw) == nil ? "Not well-formed XML" : "Format XML")
        }
    }

    private var rawLanguage: CodeLanguage {
        switch body_.language {
        case .json: return .json
        case .javascript: return .javascript
        case .xml, .html: return .markup
        case .text: return .plain
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The full row of radio buttons when it fits, a compact menu when the editor is narrow.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    ForEach(BodyMode.allCases, id: \.self) { m in
                        Button { body_.mode = m } label: {
                            HStack(spacing: 5) {
                                Image(systemName: body_.mode == m ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(body_.mode == m ? Brand.accent : Palette.textSecondary)
                                Text(m.title)
                            }
                            .font(.system(size: 12))
                            .fixedSize()
                        }
                        .buttonStyle(.plain)
                    }
                    languageMenu
                    Spacer(minLength: 12)
                    jsonTools
                }
                HStack(spacing: 10) {
                    Picker("", selection: $body_.mode) {
                        ForEach(BodyMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    languageMenu
                    Spacer(minLength: 8)
                    jsonTools
                }
            }
            switch body_.mode {
            case .none:
                Text("This request does not have a body").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .raw:
                CodeEditor(text: $body_.raw, editable: editable, language: rawLanguage, lineNumbers: true,
                           errorOffset: issue?.offset)
            case .formData:
                KVTable(rows: $body_.form, allowFiles: true)
            case .urlencoded:
                KVTable(rows: $body_.urlencoded)
            case .binary:
                HStack {
                    TextField("file path", text: $body_.binaryPath).textFieldStyle(.roundedBorder)
                    Button("Choose File…") { if let p = pickFile() { body_.binaryPath = p } }
                }
                Spacer()
            case .graphql:
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("QUERY").font(.caption).foregroundStyle(.secondary)
                        CodeEditor(text: $body_.graphqlQuery, editable: editable, language: .javascript, lineNumbers: true)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("GRAPHQL VARIABLES").font(.caption).foregroundStyle(.secondary)
                        CodeEditor(text: $body_.graphqlVariables, editable: editable, language: .json, lineNumbers: true)
                    }
                }
            }
        }
    }
}

struct ScriptsSection: View {
    @Binding var scripts: Scripts
    @Binding var pane_: ScriptPane?
    var editable: Bool = true
    var preHint = "Runs before every request"
    var postHint = "Runs after every response"
    @UIState private var insert: CodeEditor.InsertRequest?

    private var pane: ScriptPane { pane_ ?? .pre }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                paneButton(.pre, "Pre-request", scripts.pre)
                paneButton(.post, "Post-response", scripts.post)
                Spacer()
            }
            .frame(width: 140)
            .padding(.trailing, 8)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(pane == .pre ? preHint : postHint)
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Menu("Snippets") {
                        ForEach(pane == .pre ? Snippets.pre : Snippets.post) { s in
                            Button(s.title) { insert = .init(text: s.code) }
                        }
                    }
                    .fixedSize()
                    .disabled(!editable)
                }
                if pane == .pre {
                    CodeEditor(text: $scripts.pre, editable: editable,
                               placeholder: ScriptHint.pre,
                               insertRequest: insert, language: .javascript, lineNumbers: true)
                        .id("pre")
                } else {
                    CodeEditor(text: $scripts.post, editable: editable,
                               placeholder: ScriptHint.post,
                               insertRequest: insert, language: .javascript, lineNumbers: true)
                        .id("post")
                }
            }
            .padding(.leading, 10)
        }
    }

    private func paneButton(_ p: ScriptPane, _ title: String, _ text: String) -> some View {
        Button { pane_ = p } label: {
            HStack {
                Text(title)
                Spacer()
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                }
            }
            .font(.system(size: 12, weight: pane == p ? .semibold : .regular))
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(pane == p ? Color.secondary.opacity(0.15) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SettingsSection: View {
    @Binding var settings: RequestSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Verify SSL certificate (off = curl -k)", isOn: $settings.verifySSL)
            Toggle("Automatically follow redirects (curl -L)", isOn: $settings.followRedirects)
            HStack {
                Text("Request timeout, s")
                TextField("30", value: $settings.timeout, format: .number)
                    .textFieldStyle(.roundedBorder).frame(width: 80)
                Text("empty = 30 s").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .toggleStyle(.switch)
        .padding(.top, 6)
    }
}

/// Query params table kept in step with the URL; rows keep their ids while you type.
struct ParamsSection: View {
    @Binding var spec: RequestSpec
    @UIState private var rows: [KV] = []

    var body: some View {
        KVTable(rows: $rows, addTitle: "Add parameter")
            .onAppear { rows = spec.params }
            .onChange(of: rows) { _, new in
                var s = spec
                s.params = new
                if s.url != spec.url { spec.url = s.url }
            }
            .onChange(of: spec.url) { _, url in
                var s = spec
                s.params = rows
                if s.url != url { rows = RequestSpec.keepingRows(rows, spec.params) }
            }
    }
}

/// What an empty script editor says.
enum ScriptHint {
    static let pre = "Your script goes here. We're ready! 🚀"
    static let post = "Your tests go here. Bring it on! 🎯"
}
