import AppKit
import PostixCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Descriptions in the model

extension AppModel {
    /// The saved request's Markdown description (documentation).
    func requestDescription(_ requestId: UUID) -> String? {
        guard let c = workspace.collection(containing: requestId), case .request(let r)? = c.item(requestId) else { return nil }
        return r.description
    }

    func setRequestDescription(_ requestId: UUID, _ text: String) {
        guard let c = workspace.collection(containing: requestId) else { return }
        updateCollection(c.id) { coll in
            coll.update(requestId) { item in if case .request(var r) = item { r.description = text; item = .request(r) } }
        }
    }

    /// A collection's or a folder's description.
    func itemDescription(_ id: UUID) -> String {
        guard let c = workspace.collection(containing: id) else { return "" }
        if c.id == id { return c.description }
        if case .folder(let f)? = c.item(id) { return f.description }
        return ""
    }

    func setItemDescription(_ id: UUID, _ text: String) {
        guard let c = workspace.collection(containing: id) else { return }
        updateCollection(c.id) { coll in
            if coll.id == id { coll.description = text; return }
            coll.update(id) { item in if case .folder(var f) = item { f.description = text; item = .folder(f) } }
        }
    }

    /// The collection's documentation page, as exported.
    func documentationHTML(_ collectionId: UUID, environment: UUID?, fill: Bool) -> String? {
        guard let c = workspace.collections.first(where: { $0.id == collectionId }) else { return nil }
        let env = environment.flatMap { id in workspace.environments.first { $0.id == id } }
        return CollectionDocs.html(c, options: .init(environment: env, fillValues: fill && env != nil, globals: workspace.globals))
    }
}

// MARK: - Export

/// Collection → "Export Documentation (HTML)…": asks for the environment, then where to save.
@MainActor
final class DocsExport: ObservableObject {
    static let shared = DocsExport()
    /// The collection whose export sheet is open.
    @Published var collectionId: UUID?

    /// Where to save; the window check swaps it for a temporary file instead of a save panel.
    static var chooseFile: (String) -> URL? = { name in
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [.html]
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    func start(_ collectionId: UUID) { self.collectionId = collectionId }
}

struct DocsExportSheet: View {
    @EnvironmentObject var app: AppModel
    let collectionId: UUID
    @State private var environment: UUID?
    @State private var fill = false
    @State private var error: String?

    var body: some View {
        let c = app.workspace.collections.first { $0.id == collectionId }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "doc.richtext").font(.system(size: 20)).foregroundStyle(Brand.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Export Documentation").font(.system(size: 15, weight: .semibold))
                    Text(c?.name ?? "").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Text("One HTML page with every request, its parameters, body, code samples and saved examples. It opens in any browser, works offline and can be printed.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Environment").foregroundStyle(.secondary)
                    Picker("", selection: $environment) {
                        Text("None").tag(UUID?.none)
                        ForEach(app.workspace.environments) { e in Text(e.name).tag(UUID?.some(e.id)) }
                    }
                    .labelsHidden().frame(width: 220)
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Toggle("Fill in values from the environment", isOn: $fill)
                        .toggleStyle(.checkbox)
                        .disabled(environment == nil)
                }
            }
            Label {
                Text("Secret variables, passwords, tokens, keys and cookies are never included — they stay as {{variables}} or <hidden>.")
            } icon: { Image(systemName: "lock.shield").foregroundStyle(Brand.green) }
            .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).font(.system(size: 11.5)).foregroundStyle(Brand.red) }
            HStack {
                Spacer()
                Button("Cancel") { DocsExport.shared.collectionId = nil }.keyboardShortcut(.cancelAction)
                Button("Export…") { export() }.keyboardShortcut(.defaultAction).disabled(c == nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { environment = app.workspace.activeEnvironmentId }
    }

    private func export() {
        guard let c = app.workspace.collections.first(where: { $0.id == collectionId }),
              let html = app.documentationHTML(collectionId, environment: environment, fill: fill) else { return }
        guard let url = DocsExport.chooseFile(CollectionDocs.fileName(c)) else { return }
        do {
            try Data(html.utf8).write(to: url, options: .atomic)
            Log.info("export", "Exported documentation of a collection (\(html.utf8.count >> 10) KB)")
            DocsExport.shared.collectionId = nil
        } catch {
            self.error = "Could not save: \(error.localizedDescription)"
            Log.error("export", "Could not export documentation: \(error.localizedDescription)")
        }
    }
}

// MARK: - Editing descriptions

/// Markdown text with Write / Preview.
struct DescriptionEditor: View {
    @Binding var text: String
    var placeholder = "Describe it in Markdown: what it does, fields, errors…"
    @UIState private var preview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("", selection: $preview) {
                    Text("Write").tag(false)
                    Text("Preview").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Text("Markdown · goes into the exported documentation").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
            }
            if preview {
                MarkdownPreview(markdown: text)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.border))
            } else {
                CodeEditor(text: $text, placeholder: placeholder, language: .plain)
            }
        }
    }
}

/// Rendered Markdown in a sandboxed web view; links open in the browser.
struct MarkdownPreview: View {
    let markdown: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VisualizerWebView(html: page)
    }

    private var page: String {
        let dark = scheme == .dark
        let body = markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "<p class=\"empty\">Nothing written yet.</p>" : Markdown.html(markdown)
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><style>
        body{margin:0;padding:14px 18px;font:13.5px/1.55 -apple-system,sans-serif;background:\(dark ? "#212226" : "#FFFFFF");color:\(dark ? "#E8E9EC" : "#1B1C20")}
        a{color:\(dark ? "#7B91F5" : "#3E5BD8")}code,pre{font:12.5px ui-monospace,Menlo,monospace}
        code{background:\(dark ? "#2C2D33" : "#F1F1F4");padding:1px 5px;border-radius:4px}
        pre{background:\(dark ? "#26272C" : "#F6F6F8");padding:10px 12px;border-radius:8px;overflow:auto}pre code{background:none;padding:0}
        table{border-collapse:collapse}th,td{border:1px solid \(dark ? "#2F3036" : "#E2E2E7");padding:4px 9px}
        blockquote{margin:0;padding-left:12px;border-left:3px solid \(dark ? "#3D3E46" : "#CFCFD6");color:\(dark ? "#9B9DA6" : "#62636C")}
        h1,h2,h3{margin:.8em 0 .3em}.empty{color:\(dark ? "#6A6C75" : "#9A9BA3")}
        </style></head><body>\(body)</body></html>
        """
    }
}

/// The request editor's Docs section: the saved request's description.
struct RequestDocsSection: View {
    @EnvironmentObject var app: AppModel
    let tab: RequestTab

    var body: some View {
        if let rid = tab.source?.requestId, app.requestDescription(rid) != nil {
            DescriptionEditor(text: Binding(get: { app.requestDescription(rid) ?? "" }, set: { app.setRequestDescription(rid, $0) }))
                .padding(.top, 4)
        } else {
            VStack(spacing: 6) {
                Image(systemName: "doc.text").font(.system(size: 22)).foregroundStyle(Palette.textTertiary)
                Text("Save the request to a collection to document it").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Shows the export sheet when a collection asks for it (context menu, collection settings).
struct DocsExportPresenter: ViewModifier {
    @ObservedObject private var export = DocsExport.shared

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { export.collectionId != nil }, set: { if !$0 { export.collectionId = nil } })) {
            if let id = export.collectionId { DocsExportSheet(collectionId: id) }
        }
    }
}
