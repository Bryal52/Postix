import PostixCore
import SwiftUI
import UniformTypeIdentifiers

struct Sidebar: View {
    @EnvironmentObject var app: AppModel
    @UIState private var search = ""
    @UIState private var showImport = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Same height as the tab strip, so the two line up.
            HStack(spacing: 4) {
                Text(app.sidebar.rawValue)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Spacer()
                Button {
                    PopupMenu.show([
                        ("New Collection", { app.newCollection() }),
                        ("New Environment", { app.newEnvironment() }),
                        ("New Flow", { app.newFlow() }),
                        ("New Request Tab", { app.addTab() }),
                    ])
                } label: {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.textSecondary)
                .focusable(false)
                .focusEffectDisabled()
                .help("New")
                Button { showImport = true } label: {
                    Image(systemName: "square.and.arrow.down").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .focusEffectDisabled()
                .foregroundStyle(Palette.textSecondary)
                .help("Import Postman collections and environments, curl (⌘O)")
                .keyboardShortcut("o", modifiers: .command)
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(height: 42)
            .padding(.top, titleBarHeight + 6)

            SearchField(text: $search, placeholder: "Search \(app.sidebar.rawValue.lowercased())")
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            Rectangle().fill(Palette.border).frame(height: 1)

            switch app.sidebar {
            case .collections: CollectionsTree(search: search)
            case .environments: EnvironmentsList(search: search)
            case .flows: if FeatureFlags.shared.on(.flows) { FlowsList(search: search) } else { FeatureOffView(feature: .flows) }
            case .history: HistoryList(search: search)
            }
        }
        .sheet(isPresented: $showImport) { ImportSheet() }
    }
}

// MARK: - Collections

struct CollectionsTree: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var flags = FeatureFlags.shared
    let search: String
    @UIState private var expanded: Set<UUID> = []
    @UIState private var seeded = false
    @UIState private var confirmDelete: UUID?
    @UIState private var dropTarget: UUID?

    private var query: String { search.trimmingCharacters(in: .whitespaces).lowercased() }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(app.workspace.collections) { c in
                    if query.isEmpty || matches(c.name) || c.allRequests.contains(where: { matches($0.name) || matches($0.spec.url) }) {
                        collectionRow(c)
                        if expanded.contains(c.id) || !query.isEmpty {
                            itemRows(c.items, collection: c.id, depth: 1)
                        }
                    }
                }
                if app.workspace.collections.isEmpty {
                    VStack(spacing: 10) {
                        Text("No collections yet").foregroundStyle(Palette.textSecondary)
                        Button("Create Collection") { app.newCollection() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                }
            }
            .padding(.vertical, 6)
        }
        .onAppear {
            if !seeded { expanded = Set(app.workspace.collections.map(\.id)); seeded = true }
            reveal(app.tab(app.selectedId)?.source?.requestId)
        }
        .onChange(of: app.selectedId) { _, id in reveal(app.tab(id)?.source?.requestId) }
        .onChange(of: app.renaming) { _, id in reveal(id) }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) { if let id = confirmDelete { app.deleteItem(id) }; confirmDelete = nil }
        } message: { Text("The collection is moved to the Trash folder inside Postix's data.") }
    }

    private var deleteTitle: String {
        guard let id = confirmDelete else { return "" }
        if let c = app.workspace.collections.first(where: { $0.id == id }) { return "Delete collection “\(c.name)”?" }
        return "Delete “\(app.workspace.collection(containing: id)?.item(id)?.name ?? "")”?"
    }

    private func matches(_ s: String) -> Bool { s.lowercased().contains(query) }

    /// Opens the folders above an item (the open request, or what's being renamed).
    private func reveal(_ id: UUID?) {
        guard let id, let c = app.workspace.collection(containing: id) else { return }
        expanded.insert(c.id)
        var p = c.parent(of: id)
        while let f = p { expanded.insert(f); p = c.parent(of: f) }
    }

    private func collectionRow(_ c: RequestCollection) -> some View {
        TreeRow(id: c.id, depth: 0, name: c.name, icon: "square.stack.3d.up", iconColor: Palette.textSecondary,
                expandable: true, expanded: expanded.contains(c.id) || !query.isEmpty, selected: isSelected(.collection(c.id)),
                dropTarget: dropTarget == c.id,
                onToggle: { toggle(c.id) }, onOpen: { toggle(c.id) })
            .contextMenu {
                Button("Add Request") { expanded.insert(c.id); app.newRequest(in: c.id, folder: nil) }
                if flags.on(.grpc) { Button("Add gRPC Request") { expanded.insert(c.id); app.newGrpcRequest(in: c.id, folder: nil) } }
                Button("Add Folder") { expanded.insert(c.id); app.newFolder(in: c.id, folder: nil) }
                Divider()
                Button("Variables and Scripts…") { app.open(.collection(c.id)) }
                if flags.on(.runner) { Button("Run collection") { app.open(.runner(c.id)) } }
                if flags.on(.mockServer) { Button(MockServers.shared.isRunning(c.id) ? "Mock Server (running)…" : "Start Mock Server") { app.startMockServer(c.id) } }
                Button("Export (Postman v2.1)…") { ImportExport.export(c) }
                if flags.on(.docs) { Button("Export Documentation (HTML)…") { DocsExport.shared.start(c.id) } }
                if Features.passwordExport { Button("Export with Password…") { ImportExport.exportLocked(c) } }
                Divider()
                Button("Rename") { app.renaming = c.id }
                Button("Duplicate") { app.duplicateItem(c.id) }
                Button("Delete", role: .destructive) { confirmDelete = c.id }
            }
            .dropDestination(for: String.self) { ids, _ in drop(ids, collection: c.id, folder: nil) } isTargeted: { dropTarget = $0 ? c.id : (dropTarget == c.id ? nil : dropTarget) }
    }

    private func itemRows(_ items: [CollectionItem], collection: UUID, depth: Int) -> AnyView {
        AnyView(ForEach(items) { item in
            switch item {
            case .folder(let f):
                if query.isEmpty || matches(f.name) || RequestCollection(name: "", items: f.items).allRequests.contains(where: { matches($0.name) || matches($0.spec.url) }) {
                    folderRow(f, collection: collection, depth: depth)
                    if expanded.contains(f.id) || !query.isEmpty {
                        itemRows(f.items, collection: collection, depth: depth + 1)
                    }
                }
            case .request(let r):
                if query.isEmpty || matches(r.name) || matches(r.spec.url) {
                    requestRow(r, collection: collection, depth: depth)
                    if expanded.contains(r.id) {
                        if flags.on(.examples) { ForEach(r.examples) { e in exampleRow(e, depth: depth + 1) } }
                    }
                }
            }
        })
    }

    private func folderRow(_ f: Folder, collection: UUID, depth: Int) -> some View {
        TreeRow(id: f.id, depth: depth, name: f.name, icon: "folder", iconColor: Palette.textSecondary,
                expandable: true, expanded: expanded.contains(f.id) || !query.isEmpty, selected: isSelected(.folder(f.id)),
                dropTarget: dropTarget == f.id,
                onToggle: { toggle(f.id) }, onOpen: { toggle(f.id) })
            .draggable(f.id.uuidString)
            .contextMenu {
                Button("Add Request") { expanded.insert(f.id); app.newRequest(in: collection, folder: f.id) }
                if flags.on(.grpc) { Button("Add gRPC Request") { expanded.insert(f.id); app.newGrpcRequest(in: collection, folder: f.id) } }
                Button("Add Folder") { expanded.insert(f.id); app.newFolder(in: collection, folder: f.id) }
                Divider()
                Button("Folder Scripts…") { app.open(.folder(f.id)) }
                if flags.on(.runner) { Button("Run folder") { app.open(.runner(f.id)) } }
                Divider()
                Button("Rename") { app.renaming = f.id }
                Button("Duplicate") { app.duplicateItem(f.id) }
                Button("Delete", role: .destructive) { confirmDelete = f.id }
            }
            .dropDestination(for: String.self) { ids, _ in drop(ids, collection: collection, folder: f.id) } isTargeted: { dropTarget = $0 ? f.id : (dropTarget == f.id ? nil : dropTarget) }
    }

    /// A saved example under its request: opens read-only.
    private func exampleRow(_ e: ResponseExample, depth: Int) -> some View {
        TreeRow(id: e.id, depth: depth, name: e.name, icon: "doc.text", iconColor: Brand.status(e.status),
                expandable: false, expanded: false, selected: isSelected(.example(e.id)), dropTarget: false,
                onToggle: {}, onOpen: { app.openExample(e.id) })
            .help("Example · \(e.status)")
            .contextMenu {
                Button("Open") { app.openExample(e.id) }
                Divider()
                Button("Rename") { app.renaming = e.id }
                Button("Delete", role: .destructive) { app.deleteExample(e.id) }
            }
    }

    private func requestRow(_ r: SavedRequest, collection: UUID, depth: Int) -> some View {
        let selected = app.tab(app.selectedId)?.source?.requestId == r.id
        return TreeRow(id: r.id, depth: depth, name: r.name, method: r.spec.method, expandable: !r.examples.isEmpty && flags.on(.examples),
                       expanded: expanded.contains(r.id), selected: selected, dropTarget: false,
                       onToggle: { toggle(r.id) }, onOpen: { app.open(request: r.id, in: collection) })
            .draggable(r.id.uuidString)
            .contextMenu {
                Button("Open") { app.open(request: r.id, in: collection) }
                Button("Copy as cURL") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(r.spec.curlString(), forType: .string)
                }
                Divider()
                Button("Rename") { app.renaming = r.id }
                Button("Duplicate") { app.duplicateItem(r.id) }
                Button("Delete", role: .destructive) { confirmDelete = r.id }
            }
            // Dropping onto a request puts the dragged item right before it.
            .dropDestination(for: String.self) { ids, _ in
                guard let c = app.workspace.collections.first(where: { $0.id == collection }) else { return false }
                let parent = c.parent(of: r.id)
                let siblings: [CollectionItem]
                if let p = parent, case .folder(let f)? = c.item(p) { siblings = f.items } else { siblings = c.items }
                return drop(ids, collection: collection, folder: parent, at: siblings.firstIndex { $0.id == r.id })
            }
    }

    private func drop(_ ids: [String], collection: UUID, folder: UUID?, at index: Int? = nil) -> Bool {
        guard let s = ids.first, let id = UUID(uuidString: s), id != folder else { return false }
        withAnimation(.easeOut(duration: 0.15)) { app.moveItem(id, toCollection: collection, folder: folder, at: index) }
        if let folder { expanded.insert(folder) } else { expanded.insert(collection) }
        return true
    }

    private func toggle(_ id: UUID) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    private func isSelected(_ kind: TabKind) -> Bool { app.tab(app.selectedId)?.kind == kind }
}

/// One row of the sidebar tree: indent, chevron, icon or method, name (editable in place).
struct TreeRow: View {
    @EnvironmentObject var app: AppModel
    let id: UUID
    let depth: Int
    let name: String
    var icon: String? = nil
    var iconColor: Color = Palette.textSecondary
    var method: String? = nil
    let expandable: Bool
    let expanded: Bool
    let selected: Bool
    let dropTarget: Bool
    let onToggle: () -> Void
    let onOpen: () -> Void
    @UIState private var hover = false
    @UIState private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if expandable {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Palette.textTertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onToggle)
                } else {
                    Color.clear
                }
            }
            .frame(width: 12)
            if let method {
                Text(method.count > 4 ? String(method.prefix(3)) : method)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Palette.method(method))
                    .frame(width: 36, alignment: .leading)
            } else if let icon {
                Image(systemName: icon).font(.system(size: 12)).foregroundStyle(iconColor).frame(width: 18)
            }
            if app.renaming == id {
                TextField("Name", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Palette.surface))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Brand.accent, lineWidth: 1.5))
                    .focused($focused)
                    .onAppear { text = name; DispatchQueue.main.async { focused = true } }
                    .onSubmit(commit)
                    .onExitCommand { app.renaming = nil }
                    .onChange(of: focused) { _, f in if !f { commit() } }
            } else {
                Text(name)
                    .font(.system(size: 12.5, weight: depth == 0 ? .medium : .regular))
                    .foregroundStyle(selected ? Palette.text : Palette.text.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, CGFloat(depth) * 16 + 14)
        .padding(.trailing, 14)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? Palette.selected : (hover ? Palette.hover : .clear))
                .padding(.horizontal, 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6).stroke(Brand.accent, lineWidth: dropTarget ? 1.5 : 0).padding(.horizontal, 8)
        )
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .simultaneousGesture(TapGesture().onEnded(onOpen))
        .simultaneousGesture(TapGesture(count: 2).onEnded { app.renaming = id })
    }

    private func commit() {
        guard app.renaming == id else { return }
        app.rename(id, to: text)
        app.renaming = nil
    }
}

// MARK: - Environments

struct EnvironmentsList: View {
    @EnvironmentObject var app: AppModel
    let search: String
    @UIState private var confirmDelete: UUID?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                row(id: nil, name: "Globals", icon: "globe", selected: app.tab(app.selectedId)?.kind == .globals) { app.open(.globals) }
                Rectangle().fill(Palette.border).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 14)
                ForEach(app.workspace.environments.filter { search.isEmpty || $0.name.lowercased().contains(search.lowercased()) }) { e in
                    row(id: e.id, name: e.name, icon: nil, selected: app.tab(app.selectedId)?.kind == .environment(e.id)) {
                        app.open(.environment(e.id))
                    }
                    .contextMenu {
                        Button(app.workspace.activeEnvironmentId == e.id ? "Deactivate" : "Set Active") {
                            app.workspace.activeEnvironmentId = app.workspace.activeEnvironmentId == e.id ? nil : e.id
                        }
                        Button("Export (Postman)…") { ImportExport.export(e) }
                        if Features.passwordExport { Button("Export with Password…") { ImportExport.exportLocked(e) } }
                        Divider()
                        Button("Rename") { app.renaming = e.id }
                        Button("Duplicate") { app.duplicateEnvironment(e.id) }
                        Button("Delete", role: .destructive) { confirmDelete = e.id }
                    }
                }
                if app.workspace.environments.isEmpty {
                    VStack(spacing: 10) {
                        Text("No environments yet").foregroundStyle(Palette.textSecondary)
                        Button("Create Environment") { app.newEnvironment() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 30)
                }
            }
            .padding(.vertical, 6)
        }
        .confirmationDialog("Delete environment?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) { if let id = confirmDelete { app.deleteEnvironment(id) }; confirmDelete = nil }
        } message: { Text("The environment file is moved to the Trash folder inside Postix's data. Its secret values are removed from the Keychain.") }
    }

    private func row(id: UUID?, name: String, icon: String?, selected: Bool, open: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            TreeRow(id: id ?? UUID(), depth: 0, name: name, icon: icon ?? "slider.horizontal.3",
                    iconColor: Palette.textSecondary, expandable: false, expanded: false,
                    selected: selected, dropTarget: false, onToggle: {}, onOpen: open)
            if let id {
                let active = app.workspace.activeEnvironmentId == id
                Button {
                    app.workspace.activeEnvironmentId = active ? nil : id
                } label: {
                    Image(systemName: active ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(active ? Brand.green : Palette.textTertiary)
                }
                .buttonStyle(.borderless)
                .help(active ? "Active environment" : "Set Active")
                .padding(.trailing, 14)
            }
        }
    }
}

// MARK: - History

struct HistoryList: View {
    @EnvironmentObject var app: AppModel
    let search: String
    @UIState private var confirmClear = false

    var body: some View {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let items = q.isEmpty ? app.history : app.history.filter {
            $0.name.lowercased().contains(q) || $0.spec.url.lowercased().contains(q) || ($0.execution.sent?.url.lowercased().contains(q) ?? false)
        }
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(HistoryStore.days(items), id: \.day) { day in
                        Section {
                            ForEach(day.items) { item in historyRow(item) }
                        } header: {
                            Text(day.day.formatted(.dateTime.day().month(.wide).year().locale(EN.locale)))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Palette.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12).padding(.vertical, 5)
                                .background(Palette.sidebar)
                        }
                    }
                    if items.isEmpty {
                        Text(app.history.isEmpty ? "Sent requests will appear here" : "Nothing found")
                            .foregroundStyle(Palette.textSecondary).frame(maxWidth: .infinity).padding(.top, 40)
                    }
                }
            }
            Divider()
            HStack {
                Text("Requests: \(app.history.count)").font(.caption).foregroundStyle(Palette.textSecondary)
                Spacer()
                Button("Export") { ImportExport.exportHistory(items) }
                    .controlSize(.small)
                    .disabled(items.isEmpty)
                    .help(q.isEmpty ? "Export history as a Postman collection" : "Export the found requests as a Postman collection")
                Button("Clear", role: .destructive) { confirmClear = true }
                    .controlSize(.small)
                    .disabled(app.history.isEmpty)
            }
            .padding(8)
        }
        .confirmationDialog("Clear all history?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) { app.clearHistory() }
        }
    }

    private func historyRow(_ item: HistoryItem) -> some View {
        let ex = item.execution
        return HStack(spacing: 6) {
            Text(item.spec.method.count > 4 ? String(item.spec.method.prefix(3)) : item.spec.method)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .foregroundStyle(Palette.method(item.spec.method))
                .frame(width: 34, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(ex.sent?.url ?? item.spec.url).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Text(item.date.formatted(Date.FormatStyle(date: .omitted, time: .standard).locale(EN.locale)) + " · " + item.name)
                    .font(.system(size: 10.5)).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let s = ex.response?.status {
                Text("\(s)").font(.system(size: 10.5, weight: .bold).monospacedDigit()).foregroundStyle(Brand.status(s))
            } else {
                Text("ERR").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Brand.red)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture { app.openHistory(item) }
        .contextMenu {
            Button("Open in Tab") { app.openHistory(item) }
            Button("Copy as cURL") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.spec.curlString(), forType: .string)
            }
            Divider()
            Button("Delete from History", role: .destructive) { app.deleteHistory(item.id) }
        }
    }
}
