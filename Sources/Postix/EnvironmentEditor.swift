import PostixCore
import SwiftUI

struct EnvironmentEditor: View {
    @AppStorage(Features.passwordExportKey) private var passwordExport = false
    @EnvironmentObject var app: AppModel
    let environmentId: UUID

    var body: some View {
        if let env = app.workspace.environments.first(where: { $0.id == environmentId }) {
            let active = app.workspace.activeEnvironmentId == env.id
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3").foregroundStyle(Brand.accent)
                    TextField("Name", text: Binding(get: { env.name }, set: { app.rename(env.id, to: $0) }))
                        .textFieldStyle(.plain)
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Button {
                        app.workspace.activeEnvironmentId = active ? nil : env.id
                    } label: {
                        Label(active ? "Active" : "Set Active", systemImage: active ? "checkmark.circle.fill" : "circle")
                    }
                    .foregroundStyle(active ? Brand.green : Palette.text)
                    .buttonStyle(QuietButtonStyle())
                    if passwordExport {
                        Menu("Export") {
                            Button("Export (Postman)…") { ImportExport.export(env) }
                            Button("Export with Password…") { ImportExport.exportLocked(env) }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Save as .postman_environment.json, or locked with a password")
                    } else {
                        Button("Export") { ImportExport.export(env) }
                            .buttonStyle(QuietButtonStyle())
                            .help("Save as .postman_environment.json")
                    }
                }
                // Reads the model, not `env`: that is a copy from when this view was built.
                EnvTable(rows: Binding(get: { app.workspace.environments.first { $0.id == environmentId }?.values ?? [] }, set: { v in app.updateEnvironment(env.id) { $0.values = v } }))
                Text("Environment scripts run before collection, folder and request scripts, for every request while the environment is active.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
        } else {
            Text("Environment deleted").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct GlobalsEditor: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "globe").foregroundStyle(Brand.accent)
                Text("Globals").font(.system(size: 16, weight: .semibold))
                Spacer()
            }
            EnvTable(rows: $app.workspace.globals, allowScripts: false)
            Text("Global variables are available in every request, with any environment.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
    }
}

/// `☐ | Variable | Value | Type` — the environment table, with script rows edited in a code editor below.
struct EnvTable: View {
    @Binding var rows: [EnvVariable]
    var allowScripts = true
    @UIState private var hovered: UUID?
    @UIState private var revealed: Set<UUID> = []
    @UIState private var openScript: UUID?
    @UIState private var live = LiveRows<EnvVariable>()

    private let rowHeight: CGFloat = 32
    private let line = Palette.border

    var body: some View {
        let _ = live.rows = $rows
        VStack(spacing: 10) {
            GeometryReader { geo in
                let keyWidth = max(170, min(320, geo.size.width * 0.3))
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Color.clear.frame(width: 34)
                        divider
                        Text("Variable").padding(.horizontal, 10).frame(width: keyWidth, alignment: .leading)
                        divider
                        Text("Value").padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
                        divider
                        Text("Type").padding(.horizontal, 10).frame(width: 170, alignment: .leading)
                        Color.clear.frame(width: 30)
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(height: 30)
                    .background(Palette.surfaceAlt)
                    Rectangle().fill(line).frame(height: 1)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { row in
                                // A view of its own, compared by value: LazyVStack asks for each row more than once,
                                // and an unchanged row is then not built again (500 rows opened 2× slower without it).
                                EnvRow(row: live.binding(row), shown: row, keyWidth: keyWidth, allowScripts: allowScripts,
                                       hovered: hovered == row.id, scriptOpen: openScript == row.id,
                                       revealed: revealed.contains(row.id), actions: rowActions)
                                    .equatable()
                                Rectangle().fill(line).frame(height: 1)
                            }
                            HStack {
                                AddRowButton(title: "Add variable") { rows.append(EnvVariable()) }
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
            .frame(minHeight: 160)

            if let id = openScript, let i = rows.firstIndex(where: { $0.id == id }), rows[i].type.isScript {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: "curlybraces").foregroundStyle(Brand.accent)
                        Text("\(rows[i].type.title): \(rows[i].key.isEmpty ? "untitled" : rows[i].key)").font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Menu("Snippets") {
                            ForEach(rows[i].type == .preScript ? Snippets.pre : Snippets.post) { s in
                                Button(s.title) { rows[i].value += (rows[i].value.isEmpty ? "" : "\n") + s.code }
                            }
                        }
                        .fixedSize()
                        Button { openScript = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                    }
                    CodeEditor(text: $rows[i].value,
                               placeholder: rows[i].type == .preScript ? ScriptHint.pre : ScriptHint.post,
                               language: .javascript, lineNumbers: true)
                        .id(id)
                }
                .frame(minHeight: 180, maxHeight: 320)
            }
        }
    }

    private var divider: some View { Rectangle().fill(line).frame(width: 1) }

    private var rowActions: EnvRow.Actions {
        EnvRow.Actions(
            hover: { id, inside in hovered = inside ? id : (hovered == id ? nil : hovered) },
            toggleScript: { id in openScript = openScript == id ? nil : id },
            openScript: { id in openScript = id },
            toggleReveal: { id in if revealed.contains(id) { revealed.remove(id) } else { revealed.insert(id) } },
            delete: { id in
                rows.removeAll { $0.id == id }
                if openScript == id { openScript = nil }
            })
    }
}

/// One row of the environment table. Equatable by what it shows, so SwiftUI rebuilds only rows that changed.
struct EnvRow: View, Equatable {
    @Binding var row: EnvVariable
    /// The row as it was when this view was built. `row` always reads the newest value, so comparing it says nothing.
    let shown: EnvVariable
    let keyWidth: CGFloat
    let allowScripts: Bool
    let hovered: Bool
    let scriptOpen: Bool
    let revealed: Bool
    let actions: Actions

    struct Actions {
        var hover: (UUID, Bool) -> Void
        var toggleScript: (UUID) -> Void
        var openScript: (UUID) -> Void
        var toggleReveal: (UUID) -> Void
        var delete: (UUID) -> Void
    }

    private static let rowHeight: CGFloat = 32

    nonisolated static func == (a: EnvRow, b: EnvRow) -> Bool {
        MainActor.assumeIsolated {
            a.shown == b.shown && a.keyWidth == b.keyWidth && a.allowScripts == b.allowScripts
                && a.hovered == b.hovered && a.scriptOpen == b.scriptOpen && a.revealed == b.revealed
        }
    }

    private var divider: some View { Rectangle().fill(Palette.border).frame(width: 1) }

    var body: some View {
        let r = shown
        HStack(spacing: 0) {
            Toggle("", isOn: $row.enabled).labelsHidden().toggleStyle(.checkbox).frame(width: 34)
            divider
            TextField(r.type.isScript ? "Script name" : "Variable", text: $row.key)
                .padding(.horizontal, 10)
                .frame(width: keyWidth, alignment: .leading)
            divider
            valueCell
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            divider
            // Drawn, not a system pop-up button: one of those per row was the slowest part of opening the table.
            // The menu itself is the system one, made on click.
            Button {
                PopupMenu.show(EnvValueType.allCases.filter { allowScripts || !$0.isScript }.map { t in
                    (t.title, { row.type = t; if t.isScript { actions.openScript(r.id) } })
                }, checked: r.type.title)
            } label: {
                HStack(spacing: 4) {
                    Text(r.type.title)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Type")
            .accessibilityValue(r.type.title)
            .fixedSize()
            .padding(.horizontal, 8)
            .frame(width: 170, alignment: .leading)
            // Made only for the row under the pointer: an AppKit button (and its tooltip) per row cost the most.
            if hovered {
                Button { actions.delete(r.id) } label: { Image(systemName: "trash").font(.system(size: 11)) }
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
        .frame(height: Self.rowHeight)
        .foregroundStyle(r.enabled ? Color.primary : Color.secondary)
        .background(scriptOpen ? Brand.accent.opacity(0.08) : (hovered ? Palette.hover : Color.clear))
        .onHover { actions.hover(r.id, $0) }
    }

    @ViewBuilder
    private var valueCell: some View {
        let r = shown
        switch r.type {
        case .preScript, .postScript:
            Button { actions.toggleScript(r.id) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "curlybraces")
                    let lines = r.value.isEmpty ? 0 : r.value.components(separatedBy: "\n").count
                    Text(lines == 0 ? "Write a script…" : firstLine(r.value) + (lines > 1 ? "  · \(lines) lines" : ""))
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Brand.accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        case .secret:
            HStack(spacing: 6) {
                if revealed {
                    TextField("Value", text: $row.value)
                } else {
                    SecureField("Value", text: $row.value)
                }
                Button { actions.toggleReveal(r.id) } label: { Image(systemName: revealed ? "eye.slash" : "eye").font(.system(size: 11)) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        case .default:
            TextField("Value", text: $row.value)
        }
    }

    private func firstLine(_ s: String) -> String {
        s.components(separatedBy: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
    }
}
