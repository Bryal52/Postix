import PostixCore
import SwiftUI

/// Settings of a collection (Variables, Scripts) or a folder (Scripts).
struct CollectionEditor: View {
    @EnvironmentObject var app: AppModel
    let itemId: UUID
    @ObservedObject private var flags = FeatureFlags.shared
    @UIState private var section = 0
    @UIState private var pane: ScriptPane?

    private var collection: RequestCollection? { app.workspace.collection(containing: itemId) }
    private var isCollection: Bool { app.workspace.collections.contains { $0.id == itemId } }

    var body: some View {
        if let c = collection {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: isCollection ? "square.stack.3d.up.fill" : "folder.fill").foregroundStyle(Brand.accent)
                    TextField("Name", text: Binding(get: { name(c) }, set: { app.rename(itemId, to: $0) }))
                        .textFieldStyle(.plain)
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    if flags.on(.runner) {
                        Button { app.open(.runner(itemId)) } label: { Label("Run", systemImage: "play.fill") }
                            .buttonStyle(QuietButtonStyle())
                    }
                    if isCollection {
                        Button("Export") { ImportExport.export(c) }.buttonStyle(QuietButtonStyle())
                        if flags.on(.docs) {
                            Button { DocsExport.shared.start(c.id) } label: { Label("Documentation", systemImage: "doc.richtext") }
                                .buttonStyle(QuietButtonStyle())
                                .help("Export Documentation (HTML)…")
                        }
                    }
                }
                // Folders have no Variables: their first section is Scripts.
                Picker("", selection: Binding(get: { !isCollection && section == 0 ? 1 : section }, set: { section = $0 })) {
                    if isCollection { Text("Variables").tag(0) }
                    Text("Scripts").tag(1)
                    if flags.on(.docs) { Text("Docs").tag(2) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                if section == 2 && !flags.on(.docs) {
                    FeatureOffView(feature: .docs)
                } else if section == 2 {
                    DescriptionEditor(text: Binding(get: { app.itemDescription(itemId) }, set: { app.setItemDescription(itemId, $0) }),
                                      placeholder: "Describe this \(isCollection ? "API" : "folder") in Markdown: what it's for, how to sign in, conventions…")
                } else if isCollection && section == 0 {
                    KVTable(rows: Binding(get: { c.variables }, set: { v in app.updateCollection(c.id) { $0.variables = v } }),
                            keyTitle: "Variable", valueTitle: "Value", addTitle: "Add variable")
                    Text("Collection variables: {{name}} in all its requests. Environment beats collection; local variables beat everything.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !flags.on(.scripts) {
                    FeatureOffView(feature: .scripts)
                } else {
                    ScriptsSection(scripts: scriptsBinding(c), pane_: $pane,
                                   preHint: "Runs before every request in this \(isCollection ? "collection" : "folder")",
                                   postHint: "Runs after every response in this \(isCollection ? "collection" : "folder")")
                }
            }
            .padding(16)
        } else {
            Text("Deleted").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func name(_ c: RequestCollection) -> String {
        isCollection ? c.name : (c.item(itemId)?.name ?? "")
    }

    private func scriptsBinding(_ c: RequestCollection) -> Binding<Scripts> {
        Binding(
            get: {
                if isCollection { return c.scripts }
                if case .folder(let f)? = c.item(itemId) { return f.scripts }
                return Scripts()
            },
            set: { s in
                app.updateCollection(c.id) { coll in
                    if coll.id == itemId { coll.scripts = s; return }
                    coll.update(itemId) { item in if case .folder(var f) = item { f.scripts = s; item = .folder(f) } }
                }
            })
    }
}
