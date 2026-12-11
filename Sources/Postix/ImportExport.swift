import AppKit
import PostixCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum ImportExport {
    /// One file or pasted text: a Postman collection, a Postman environment (or globals), or a curl command.
    /// Returns what was imported, for the message under the import box.
    static func importText(_ data: Data, into app: AppModel) -> Result<String, Error> {
        let r = importData(data, into: app)
        switch r {
        case .success(let s): Log.info("import", s)
        case .failure(let e): Log.error("import", "Import failed: \(e.localizedDescription)")
        }
        return r
    }

    private static func importData(_ data: Data, into app: AppModel) -> Result<String, Error> {
        let text = String(decoding: data, as: UTF8.self)
        if RequestSpec.looksLikeCurl(text) {
            do {
                let spec = try RequestSpec(pastedCurl: text)
                app.addTab()
                app.updateTab(app.selectedId) { $0.spec = spec; $0.editor = spec.body.mode != .none ? .body : .params }
                return .success("curl opened in a new tab")
            } catch { return .failure(error) }
        }
        if let c = try? RequestCollection(postman: data) {
            var c = c
            // Importing the same collection twice keeps both.
            if app.workspace.collections.contains(where: { $0.id == c.id }) { c.id = UUID() }
            app.workspace.collections.append(c)
            app.sidebar = .collections
            return .success("Collection \u{201C}\(c.name)\u{201D}: \(c.allRequests.count) requests" + (ImportNotes.of(c).map { ". " + $0 } ?? ""))
        }
        do {
            var e = try RequestEnvironment(postman: data)
            let isGlobals = text.contains(#""_postman_variable_scope": "globals""#) || text.contains(#""_postman_variable_scope":"globals""#)
            if isGlobals {
                var g = RequestEnvironment(name: "", values: app.workspace.globals)
                for v in e.values {
                    if let i = g.values.firstIndex(where: { $0.key == v.key }) { g.values[i] = v } else { g.values.append(v) }
                }
                app.workspace.globals = g.values
                return .success("Globals: \(e.values.count) variables")
            }
            if app.workspace.environments.contains(where: { $0.id == e.id }) { e.id = UUID() }
            app.workspace.environments.append(e)
            app.sidebar = .environments
            return .success("Environment \u{201C}\(e.name)\u{201D}: \(e.values.count) variables" + (ImportNotes.of(e).map { ". " + $0 } ?? ""))
        } catch {
            return .failure(NSError(domain: "Postix", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Not recognized: expected a Postman v2.1 collection, a Postman environment or a curl command"]))
        }
    }

    static func export(_ c: RequestCollection) {
        save((try? c.postmanJSON()), name: c.postmanFileName)
    }

    static func export(_ e: RequestEnvironment) {
        save((try? e.postmanJSON()), name: e.postmanFileName)
    }

    /// History as a Postman collection: a folder per day, requests as they were sent.
    static func exportHistory(_ items: [HistoryItem]) {
        let day = DateFormatter(); day.locale = EN.locale; day.dateFormat = "yyyy-MM-dd"
        let c = HistoryStore.collection(items, name: "Postix History \(day.string(from: Date()))")
        save((try? c.postmanJSON()), name: c.postmanFileName)
    }

    private static func save(_ data: Data?, name: String) {
        guard let data else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
                Log.info("export", "Exported \(name) to \(url.path)")
            } catch {
                Log.error("export", "Could not export \(name): \(error.localizedDescription)")
                NSAlert(error: error).runModal()
            }
        }
    }
}

/// Import: drop files, pick them, or paste JSON / curl.
struct ImportSheet: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @UIState private var text = ""
    @UIState private var messages: [(ok: Bool, text: String)] = []
    @UIState private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import").font(.headline)
            Text("Postman collections (v2.1), Postman environments and globals, or a curl command.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(spacing: 8) {
                Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 26, weight: .light)).foregroundStyle(Brand.accent)
                Text("Drop files here").foregroundStyle(.secondary)
                Button("Choose Files…") { pick() }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 120)
            .background(RoundedRectangle(cornerRadius: 10).fill(Brand.accent.opacity(targeted ? 0.12 : 0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Brand.accent.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [5])))
            .dropDestination(for: URL.self) { urls, _ in load(urls); return true } isTargeted: { targeted = $0 }

            Text("Or paste text").font(.caption).foregroundStyle(.secondary)
            CodeEditor(text: $text, placeholder: "{ \"info\": …, \"item\": [ … ] }   or   curl 'https://…'", language: .json)
                .frame(height: 150)
            ForEach(Array(messages.enumerated()), id: \.offset) { _, m in
                Label(m.text, systemImage: m.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(m.ok ? Brand.green : Brand.red)
                    .font(.system(size: 12))
            }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import") {
                    report(ImportExport.importText(Data(text.utf8), into: app), name: nil)
                    text = ""
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 560)
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json, .plainText, .data]
        if panel.runModal() == .OK { load(panel.urls) }
    }

    private func load(_ urls: [URL]) {
        for url in urls {
            do { report(ImportExport.importText(try Data(contentsOf: url), into: app), name: url.lastPathComponent) } catch {
                messages.append((false, "\(url.lastPathComponent): \(error.localizedDescription)"))
            }
        }
    }

    private func report(_ r: Result<String, Error>, name: String?) {
        let prefix = name.map { $0 + ": " } ?? ""
        switch r {
        case .success(let s): messages.append((true, prefix + s))
        case .failure(let e): messages.append((false, prefix + e.localizedDescription))
        }
    }
}
