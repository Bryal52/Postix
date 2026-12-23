import AppKit
import PostixCore
import SwiftUI

enum ResponseTab: String, CaseIterable, Identifiable {
    case body = "Body", visualize = "Visualize", headers = "Headers", cookies = "Cookies", tests = "Test Results", console = "Console"
    var id: String { rawValue }
}

/// The lower half of a request tab: what came back.
struct ResponseView: View {
    let execution: Execution?
    let running: Bool
    /// When set, clicking a value in the Pretty JSON body reports its path and value (flows: "save as variable").
    var onPick: ((String, String) -> Void)?
    /// When set, the response menu offers "Compare with…" (request tabs).
    var onCompare: (() -> Void)?
    /// When set, the response menu offers "Save as Example…" (request tabs). See Examples.swift.
    var exampleSaver: ExampleSaver?
    @UIState private var exampleName: String?
    @UIState private var tab: ResponseTab

    init(execution: Execution?, running: Bool, initialTab: ResponseTab = .body, onPick: ((String, String) -> Void)? = nil) {
        self.execution = execution
        self.running = running
        self.onPick = onPick
        _tab = UIState(initialValue: initialTab)
    }
    @UIState private var raw = false
    @UIState private var testFilter = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if running && execution == nil {
                placeholder(icon: nil, text: "Sending request…")
            } else if let ex = execution {
                header(ex)
                Divider()
                content(ex)
                    .padding(.top, 8)
            } else {
                placeholder(icon: "paperplane", text: "Press Send to get a response")
            }
        }
        .alert("Save as Example", isPresented: Binding(get: { exampleName != nil }, set: { if !$0 { exampleName = nil } })) {
            TextField("Name", text: Binding(get: { exampleName ?? "" }, set: { exampleName = $0 }))
            Button("Save") {
                let n = (exampleName ?? "").trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { exampleSaver?.save(n) }
                exampleName = nil
            }
            Button("Cancel", role: .cancel) { exampleName = nil }
        } message: {
            Text("The response is saved under this request. It shows in the sidebar and the mock server answers with it.")
        }
    }

    private func placeholder(icon: String?, text: String) -> some View {
        VStack(spacing: 10) {
            if let icon {
                Image(systemName: icon).font(.system(size: 30, weight: .light)).foregroundStyle(Brand.accent.opacity(0.6))
            } else {
                ProgressView().controlSize(.small)
            }
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Header: sections on the left, status · time · size on the right

    private func header(_ ex: Execution) -> some View {
        // Everything in one row when it fits. In a narrow pane (Runner, Flows) the status goes above the sections,
        // so no section is cut off; they scroll only if even that is too narrow.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                HStack(spacing: 2) { sectionButtons(ex) }
                Spacer(minLength: 8)
                statusAndCopy(ex)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 2) { statusAndCopy(ex); Spacer(minLength: 0) }.padding(.leading, 6)
                HStack(spacing: 2) { sectionButtons(ex) }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 2) { statusAndCopy(ex); Spacer(minLength: 0) }.padding(.leading, 6)
                ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 2) { sectionButtons(ex) } }
            }
        }
    }

    @ViewBuilder private func statusAndCopy(_ ex: Execution) -> some View {
        statusBlock(ex).fixedSize()
        CopyButton(help: "Copy \(tab == .body ? "response body" : tab.rawValue.lowercased())") { copyText(ex) }
    }

    /// What the open response tab shows, as text.
    /// Visualize stays chosen across sends; a run without pm.visualizer.set shows Body meanwhile.
    private func current(_ ex: Execution) -> ResponseTab { tab == .visualize && (ex.visualization == nil || !Feature.visualizer.isOn) ? .body : tab }

    private func copyText(_ ex: Execution) -> String {
        switch current(ex) {
        case .body:
            guard let r = ex.response else { return ex.error ?? "" }
            let shown = BodyCache.get(ex.id, r.body)
            return raw ? shown.text : shown.pretty
        case .headers: return CopyText.headers(ex.response?.headers ?? [])
        case .cookies: return CopyText.cookies(cookies(ex))
        case .tests: return CopyText.tests(ex.tests)
        case .console: return ex.logs.joined(separator: "\n")
        case .visualize: return ex.visualization?.html ?? ""
        }
    }

    @ViewBuilder
    private func sectionButtons(_ ex: Execution) -> some View {
            // Visualize only after a Post-response script called pm.visualizer.set
            ForEach(ResponseTab.allCases.filter { $0 != .visualize || (ex.visualization != nil && Feature.visualizer.isOn) }) { t in
                Button { tab = t } label: {
                    HStack(spacing: 4) {
                        Text(t.rawValue)
                        if let b = badge(t, ex) {
                            Text(b.text).font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(b.color)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(b.color.opacity(0.13)))
                        }
                    }
                    .font(.system(size: 12, weight: current(ex) == t ? .semibold : .regular))
                    .foregroundStyle(current(ex) == t ? Color.primary : Color.secondary)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .overlay(alignment: .bottom) {
                        if current(ex) == t { Capsule().fill(Brand.accent).frame(height: 2.5).padding(.horizontal, 6) }
                    }
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
    }

    @ViewBuilder
    private func statusBlock(_ ex: Execution) -> some View {
        HStack(spacing: 0) {
            if running { ProgressView().controlSize(.small).padding(.trailing, 6) }
            if let r = ex.response {
                Pill(text: "\(r.status) \(HTTPStatus.reason(r.status))", color: Brand.status(r.status))
                    .help("Response status")
                let arrived = ex.date.addingTimeInterval(r.durationMs / 1000)
                Text(arrived, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
                    .help("Received at \(arrived.formatted(.dateTime.day().month().hour().minute().second()))")
                Text(Brand.durationText(r.durationMs))
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Brand.duration(r.durationMs))
                    .padding(.leading, 6)
                    .help("Response time: the longer, the redder")
                Text(EN.bytes(r.body.count))
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Brand.teal)
                    .padding(.leading, 6)
                    .help("Response body size")
                Menu {
                    Button("Save Response to File…") { saveBody(r) }
                    Button("Copy Body") { copy(String(decoding: r.body, as: UTF8.self)) }
                    if let onCompare {
                        Divider()
                        Button("Compare with…") { onCompare() }
                    }
                    if let saver = exampleSaver {
                        Divider()
                        Button(saver.blocker.map { "Save as Example… (\($0.lowercased()))" } ?? "Save as Example…") {
                            exampleName = "\(r.status) \(HTTPStatus.reason(r.status))"
                        }
                        .disabled(saver.blocker != nil)
                    }
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.leading, 6)
            } else if ex.skipped {
                Pill(text: "Skipped", color: .secondary)
            } else if ex.error != nil {
                Pill(text: "Error", color: Brand.red)
            }
        }
    }

    private func badge(_ t: ResponseTab, _ ex: Execution) -> (text: String, color: Color)? {
        switch t {
        case .body: return nil
        case .headers: return ex.response.map { ("\($0.headers.count)", .secondary) }
        case .cookies:
            let n = cookies(ex).count
            return n > 0 ? ("\(n)", .secondary) : nil
        case .tests:
            let total = ex.tests.count + (ex.scriptError == nil ? 0 : 1)
            return total > 0 ? ("\(ex.passed)/\(total)", ex.failed == 0 ? Brand.green : Brand.red) : nil
        case .console: return ex.logs.isEmpty ? nil : ("\(ex.logs.count)", .secondary)
        case .visualize: return nil
        }
    }

    private func cookies(_ ex: Execution) -> [Cookie] {
        guard let r = ex.response, let url = ex.sent.flatMap({ URL(string: $0.url) }) else { return [] }
        return Cookie.from(headers: r.headers, url: url)
    }

    // MARK: Sections

    @ViewBuilder
    private func content(_ ex: Execution) -> some View {
        if let e = ex.error {
            errorBox(e)
                .padding(.bottom, 8)
        }
        switch tab {
        case .body: bodyView(ex)
        case .headers: pairs(ex.response?.headers.map { ($0.name, $0.value) } ?? [], empty: "No headers")
        case .cookies: cookiesView(cookies(ex))
        case .tests: testsView(ex)
        case .console: consoleView(ex)
        case .visualize:
            if let v = ex.visualization { VisualizerPane(visualization: v) } else { bodyView(ex) }
        }
    }

    private func errorBox(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.red)
            Text(text).textSelection(.enabled).font(.system(size: 12))
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Brand.red.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Brand.red.opacity(0.25)))
    }

    @ViewBuilder
    private func bodyView(_ ex: Execution) -> some View {
        if let r = ex.response {
            let shown = BodyCache.get(ex.id, r.body)
            let text = shown.text, lang = shown.lang
            VStack(alignment: .leading, spacing: 6) {
                Picker("", selection: $raw) {
                    Text("Pretty").tag(false)
                    Text("Raw").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .overlay(alignment: .leading) {
                    if onPick != nil, lang == .json, !raw {
                        Label("Click a value to save it as a variable", systemImage: "hand.point.up.left")
                            .font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary)
                            .fixedSize()
                            .offset(x: 150)
                    }
                }
                if r.body.isEmpty {
                    Text(ex.note ?? "Empty response body").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if raw || r.body.count > 20_000_000 {
                    CodeEditor(text: .constant(text), editable: false, language: .plain)
                } else {
                    let pretty = shown.pretty
                    // Highlighting only up to 400 KB, line numbers and folding up to 2 MB: big bodies stay quick to open.
                    CodeEditor(text: .constant(pretty), editable: false, language: r.body.count > 400_000 ? .plain : lang,
                               lineNumbers: r.body.count <= 2_000_000,
                               onClick: onPick.map { pick in { offset in
                                   if let hit = JSONPath.path(at: offset, in: pretty) { pick(hit.path, hit.value) }
                               } })
                        .id(ex.id)
                }
            }
        } else if ex.error == nil {
            Text(ex.skipped ? "Request skipped by a script (pm.execution.skipRequest)" : "No response")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Spacer()
        }
    }

    private func pairs(_ rows: [(String, String)], empty: String) -> some View {
        Group {
            if rows.isEmpty {
                Text(empty).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            HStack(alignment: .top, spacing: 0) {
                                Text(row.0).fontWeight(.semibold).foregroundStyle(Color(nsColor: Syntax.color(.key)))
                                    .frame(width: 240, alignment: .leading)
                                Text(row.1).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            Divider()
                        }
                    }
                }
                .background(Palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Palette.border))
            }
        }
    }

    private func cookiesView(_ list: [Cookie]) -> some View {
        Group {
            if list.isEmpty {
                Text("The server sent no cookies").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(list) {
                    TableColumn("Name") { c in Text(c.name).fontWeight(.semibold).font(.system(size: 12, design: .monospaced)) }
                    TableColumn("Value") { c in Text(c.value).textSelection(.enabled).font(.system(size: 12, design: .monospaced)) }
                    TableColumn("Domain") { c in Text(c.domain) }
                    TableColumn("Path") { c in Text(c.path).font(.system(size: 12, design: .monospaced)) }.width(min: 40, ideal: 60)
                    TableColumn("Expires") { c in Text(c.expires.map { $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(EN.locale)) } ?? "Session") }
                    TableColumn("HttpOnly") { c in Text(c.httpOnly ? "✓" : "") }.width(min: 50, ideal: 60)
                    TableColumn("Secure") { c in Text(c.secure ? "✓" : "") }.width(min: 44, ideal: 54)
                }
            }
        }
    }

    private func testsView(_ ex: Execution) -> some View {
        let all = ex.tests
        let shown = all.filter { testFilter == 0 || (testFilter == 1 ? ($0.passed && $0.skipped != true) : !$0.passed) }
        return VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $testFilter) {
                Text("All").tag(0)
                Text("Passed").tag(1)
                Text("Failed").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if let e = ex.scriptError {
                errorBox("Post-response script error: \(e)")
            }
            if all.isEmpty && ex.scriptError == nil {
                Text("This request has no tests. Add pm.test(…) under Scripts → Post-response.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { _, t in
                            HStack(alignment: .top, spacing: 10) {
                                Pill(text: t.skipped == true ? "SKIP" : (t.passed ? "PASS" : "FAIL"),
                                     color: t.skipped == true ? .secondary : (t.passed ? Brand.green : Brand.red), size: 10)
                                    .frame(width: 46, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.name).font(.system(size: 12.5))
                                    if let e = t.error { Text(e).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Brand.red) }
                                }
                                .textSelection(.enabled)
                                Spacer()
                            }
                            .padding(.vertical, 6)
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func consoleView(_ ex: Execution) -> some View {
        Group {
            if ex.logs.isEmpty {
                Text("Script output from console.log appears here").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CodeEditor(text: .constant(ex.logs.joined(separator: "\n")), editable: false, language: .plain)
            }
        }
    }

    private func copy(_ s: String) { Clipboard.copy(s) }

    private func saveBody(_ r: HTTPResponse) {
        let panel = NSSavePanel()
        let type = r.header("Content-Type") ?? ""
        panel.nameFieldStringValue = type.contains("json") ? "response.json" : (type.contains("html") ? "response.html" : "response.txt")
        if panel.runModal() == .OK, let url = panel.url { try? r.body.write(to: url) }
    }
}

enum HTTPStatus {
    static func reason(_ code: Int) -> String {
        let known: [Int: String] = [
            100: "Continue", 101: "Switching Protocols", 200: "OK", 201: "Created", 202: "Accepted", 204: "No Content",
            206: "Partial Content", 301: "Moved Permanently", 302: "Found", 303: "See Other", 304: "Not Modified",
            307: "Temporary Redirect", 308: "Permanent Redirect", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
            404: "Not Found", 405: "Method Not Allowed", 406: "Not Acceptable", 408: "Request Timeout", 409: "Conflict",
            410: "Gone", 413: "Payload Too Large", 415: "Unsupported Media Type", 422: "Unprocessable Entity",
            429: "Too Many Requests", 500: "Internal Server Error", 501: "Not Implemented", 502: "Bad Gateway",
            503: "Service Unavailable", 504: "Gateway Timeout",
        ]
        return known[code] ?? HTTPURLResponse.localizedString(forStatusCode: code).capitalized
    }
}

/// The response body as text, its language and its Pretty form, worked out once per response.
/// SwiftUI redraws the response on every keystroke in the request; re-formatting a 1 MB JSON each time cost ~90 ms.
@MainActor
enum BodyCache {
    struct Entry { let text: String; let lang: CodeLanguage; let pretty: String }
    private static var entries: [UUID: Entry] = [:]
    private static var order: [UUID] = []

    static func get(_ id: UUID, _ body: Data) -> Entry {
        if let e = entries[id] { return e }
        let text = String(decoding: body, as: UTF8.self)
        let lang = Syntax.detect(text)
        let pretty: String
        if lang == .json && body.count <= 20_000_000 { pretty = JSONFormat.pretty(text) }
        else if lang == .markup && body.count <= 20_000_000 && XMLFormat.looksLikeXML(text) { pretty = XMLFormat.pretty(text) ?? text }
        else { pretty = text }
        let e = Entry(text: text, lang: lang, pretty: pretty)
        entries[id] = e; order.append(id)
        if order.count > 12 { entries[order.removeFirst()] = nil }   // a few open tabs' worth
        return e
    }
}
