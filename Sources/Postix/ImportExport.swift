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

    /// Asks for a password (twice when `confirm`): a modal alert; replaced in the UI check.
    static var askPassword: (_ title: String, _ message: String, _ confirm: Bool) -> String? = { title, message, confirm in
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirm ? "Export" : "Open")
        alert.addButton(withTitle: "Cancel")
        let first = NSSecureTextField(frame: NSRect(x: 0, y: confirm ? 30 : 0, width: 260, height: 24))
        first.placeholderString = "Password"
        let second = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        second.placeholderString = "Repeat the password"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: confirm ? 54 : 24))
        box.addSubview(first)
        if confirm { box.addSubview(second); first.nextKeyView = second }
        alert.accessoryView = box
        alert.window.initialFirstResponder = first
        while alert.runModal() == .alertFirstButtonReturn {
            let pw = first.stringValue
            if pw.count < PasswordFile.minimumPasswordLength {
                alert.informativeText = "The password needs at least \(PasswordFile.minimumPasswordLength) characters."
                if !confirm { return pw }
                continue
            }
            if confirm && pw != second.stringValue { alert.informativeText = "The two passwords are different."; continue }
            return pw
        }
        return nil
    }

    private static func importData(_ data: Data, into app: AppModel) -> Result<String, Error> {
        // A file locked with a password (Export with Password…): ask, open, then import what's inside
        if PasswordFile.isLocked(data) {
            let text = String(decoding: data, as: UTF8.self)
            guard let pw = askPassword("This file is locked with a password", "Enter the password it was exported with.", false) else {
                return .failure(NSError(domain: "Postix", code: 2, userInfo: [NSLocalizedDescriptionKey: "Not imported: no password"]))
            }
            do { return importData(try PasswordFile.unlock(text, password: pw), into: app) } catch { return .failure(error) }
        }
        let text = String(decoding: data, as: UTF8.self)
        if RequestSpec.looksLikeCurl(text) {
            do {
                let spec = try RequestSpec(pastedCurl: text)
                app.addTab()
                app.updateTab(app.selectedId) { $0.spec = spec; $0.editor = spec.body.mode != .none ? .body : .params }
                return .success("curl opened in a new tab")
            } catch { return .failure(error) }
        }
        // OpenAPI / Swagger, Insomnia, HAR (before Postman: a Postman collection never looks like these)
        if !Feature.foreignImport.isOn, (try? ForeignImport.importFile(data)) ?? nil != nil {
            return .failure(NSError(domain: "Postix", code: 1, userInfo: [NSLocalizedDescriptionKey: Feature.foreignImport.offNote]))
        }
        if Feature.foreignImport.isOn { do {
            if let r = try ForeignImport.importFile(data) {
                var c = r.collection
                if app.workspace.collections.contains(where: { $0.id == c.id }) { c.id = UUID() }
                app.workspace.collections.append(c)
                app.workspace.environments += r.environments
                app.sidebar = .collections
                Log.info("import", "\(r.format): \(c.allRequests.count) requests, \(r.environments.count) environments")
                return .success("\(r.format) \u{201C}\(c.name)\u{201D}: \(c.allRequests.count) requests"
                                + (r.environments.isEmpty ? "" : ", \(r.environments.count) environments"))
            }
        } catch { return .failure(error) } }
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
                "Not recognized: expected a Postman collection or environment, OpenAPI/Swagger, Insomnia, HAR or a curl command"]))
        }
    }

    static func export(_ c: RequestCollection) {
        save((try? c.postmanJSON()), name: c.postmanFileName)
    }

    static func export(_ e: RequestEnvironment) {
        save((try? e.postmanJSON()), name: e.postmanFileName)
    }

    /// The same Postman JSON, locked with a password (PasswordFile): safe to send or keep as a backup.
    static func exportLocked(_ c: RequestCollection) { saveLocked((try? c.postmanJSON()), name: c.postmanFileName, what: "collection") }
    static func exportLocked(_ e: RequestEnvironment) { saveLocked((try? e.postmanJSON()), name: e.postmanFileName, what: "environment, secret values included") }

    static func lockedFileName(_ name: String) -> String {
        (name.hasSuffix(".json") ? String(name.dropLast(5)) : name) + ".postix"
    }

    private static func saveLocked(_ data: Data?, name: String, what: String) {
        guard let data, let pw = askPassword("Export with a password", "The \(what) is encrypted (AES-256). Without the password nobody can open the file — keep it somewhere safe.", true) else { return }
        do {
            let text = try PasswordFile.lock(data, password: pw)
            save(Data(text.utf8), name: lockedFileName(name), type: .data)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// History as a Postman collection: a folder per day, requests as they were sent.
    static func exportHistory(_ items: [HistoryItem]) {
        let day = DateFormatter(); day.locale = EN.locale; day.dateFormat = "yyyy-MM-dd"
        let c = HistoryStore.collection(items, name: "Postix History \(day.string(from: Date()))")
        save((try? c.postmanJSON()), name: c.postmanFileName)
    }

    private static func save(_ data: Data?, name: String, type: UTType = .json) {
        guard let data else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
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
            Text("Postman collections (v2.1), environments and globals; OpenAPI 3 and Swagger 2 (JSON or YAML); Insomnia; HAR; a curl command; or a .postix file locked with a password.")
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
            CodeEditor(text: $text, placeholder: "Postman, OpenAPI / Swagger (JSON or YAML), Insomnia, HAR   or   curl 'https://…'", language: .json)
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
