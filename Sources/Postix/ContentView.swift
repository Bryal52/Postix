import PostixCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var flags = FeatureFlags.shared
    @AppStorage("sidebarWidth") private var sidebarWidth = 280.0
    @AppStorage("sidebarHidden") private var sidebarHidden = false
    @UIState private var dragStart: Double?

    var body: some View {
        if app.locked {
            LockScreen()
                .background(WindowChrome())
                .ignoresSafeArea()
                .tint(Brand.accent)
                .foregroundStyle(Palette.text)
        } else {
            unlocked
        }
    }

    private var unlocked: some View {
        HStack(spacing: 0) {
            Rail(sidebarHidden: $sidebarHidden)
            if !sidebarHidden {
                Sidebar()
                    .frame(width: sidebarWidth)
                    .background(Palette.sidebar)
                    .overlay(alignment: .trailing) { resizeHandle }
            }
            Rectangle().fill(Palette.border).frame(width: 1)
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    // Online / Offline sits in the title band, right above the environment picker.
                    Color.clear.frame(height: titleBarHeight)
                        .overlay(alignment: .trailing) { if flags.on(.networkMode) { NetworkModePill().padding(.trailing, 10).padding(.top, 4) } }
                    HStack(spacing: 0) {
                        TabStrip()
                        EnvironmentPicker()
                            .padding(.horizontal, 10)
                    }
                }
                .background(Palette.chrome)
                Rectangle().fill(Palette.border).frame(height: 1)
                if !app.problems.isEmpty { problemsBanner }
                TabBody(id: app.selectedId)
                    .id(app.selectedId)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.page)
                    .overlay(alignment: .bottomTrailing) { if flags.on(.bugReport) { BugButton() } }
            }
            .overlay(alignment: .topTrailing) { NetworkModeHint().padding(.top, titleBarHeight + 2).padding(.trailing, 12) }
        }
        .background(WindowChrome())
        .ignoresSafeArea()
        // No blue focus rings around buttons and menus anywhere in the window.
        .focusEffectDisabled()
        .tint(Brand.accent)
        .foregroundStyle(Palette.text)
        .environment(\.locale, EN.locale)
        .sheet(isPresented: Binding(get: { app.saveAsTab != nil }, set: { if !$0 { app.saveAsTab = nil } })) {
            if let id = app.saveAsTab { SaveAsSheet(tabId: id) }
        }
        .sheet(isPresented: $app.bugReportOpen) { BugReportSheet() }
        .modifier(DocsExportPresenter())
        .sheet(isPresented: Binding(get: { app.compareTab != nil }, set: { if !$0 { app.compareTab = nil } })) {
            if let id = app.compareTab { CompareSheet(tabId: id) }
        }
        .overlay { if app.searchOpen && flags.on(.search) { SearchPanel() } }
        .onAppear { [weak app] in
            VariableHover.provider = { name in app?.variableInfo(name) ?? VariableInfo(name: name, value: nil, scope: "") }
            VariableHover.onAdd = { name in app?.addUndefinedVariable(name) }
            SetAsVariableMenu.handler = { tv in app?.setAsVariable(in: tv) }
        }
    }

    /// Drag the sidebar's right edge to resize it.
    private var resizeHandle: some View {
        Color.clear
            .frame(width: 6)
            .contentShape(Rectangle())
            .onHover { h in if h { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    let start = dragStart ?? sidebarWidth
                    if dragStart == nil { dragStart = sidebarWidth }
                    sidebarWidth = min(460, max(220, start + v.translation.width))
                }
                .onEnded { _ in dragStart = nil })
            .offset(x: 3)
    }

    private var problemsBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.amber)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(app.problems, id: \.self) { Text($0).font(.system(size: 11.5)).textSelection(.enabled) }
                Text("These files are left untouched: you can fix them by hand in ~/Library/Application Support/Postix.")
                    .font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Button { app.problems = [] } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .padding(10)
        .background(Brand.amber.opacity(0.12))
    }
}

/// The left rail: sections as icons with labels, the sidebar toggle and the theme switch.
struct Rail: View {
    @EnvironmentObject var app: AppModel
    @Binding var sidebarHidden: Bool
    @AppStorage(Appearance.key) private var appearance = Appearance.system.rawValue
    @ObservedObject private var flags = FeatureFlags.shared

    var body: some View {
        VStack(spacing: 4) {
            // Room for the window's traffic lights.
            Color.clear.frame(height: titleBarHeight + 14)
            ForEach(SidebarSection.allCases.filter { $0 != .flows || flags.on(.flows) }) { s in
                item(s)
            }
            Spacer()
            Button { withAnimation(.easeOut(duration: 0.15)) { sidebarHidden.toggle() } } label: {
                Image(systemName: "sidebar.left").font(.system(size: 14))
                    .frame(width: 36, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .focusEffectDisabled()
            .foregroundStyle(Palette.textSecondary)
            .help(sidebarHidden ? "Show sidebar" : "Hide sidebar")
            Menu {
                ForEach(Appearance.allCases) { a in
                    Button { set(a) } label: {
                        if a.rawValue == appearance { Label(a.title, systemImage: "checkmark") } else { Text(a.title) }
                    }
                }
            } label: {
                Image(systemName: (Appearance(rawValue: appearance) ?? .system).icon)
                    .font(.system(size: 14))
                    .frame(width: 36, height: 30)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .focusable(false)
            .focusEffectDisabled()
            .help("Appearance: \((Appearance(rawValue: appearance) ?? .system).title)")
            .padding(.bottom, 12)
        }
        .frame(width: 78)
        .frame(maxHeight: .infinity)
        .background(Palette.rail)
        .overlay(alignment: .trailing) { Rectangle().fill(Palette.border).frame(width: 1) }
    }

    private func set(_ a: Appearance) {
        appearance = a.rawValue
        Appearance.apply(a)
    }

    private func item(_ s: SidebarSection) -> some View {
        let on = app.sidebar == s && !sidebarHidden
        return Button {
            if app.sidebar == s { withAnimation(.easeOut(duration: 0.15)) { sidebarHidden.toggle() } } else {
                app.sidebar = s
                sidebarHidden = false
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: s.icon).font(.system(size: 15, weight: on ? .semibold : .regular))
                Text(s.short).font(.system(size: 9, weight: .medium)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(on ? Brand.accent : Palette.textSecondary)
            .frame(width: 68, height: 46)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Palette.selected : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .help(s.rawValue)
    }
}

/// Lets the content run under the title bar (traffic lights over the rail) and the window move by its background.
struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { configure(v.window) }
        return v
    }

    func updateNSView(_ v: NSView, context: Context) { DispatchQueue.main.async { configure(v.window) } }

    private func configure(_ w: NSWindow?) {
        w?.acceptsMouseMovedEvents = true   // hover cards over {{variables}}
        guard let w, !w.titlebarAppearsTransparent else { return }
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.styleMask.insert(.fullSizeContentView)
        w.isMovableByWindowBackground = true
    }
}

/// What the selected tab shows.
struct TabBody: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var flags = FeatureFlags.shared
    let id: UUID

    var body: some View {
        if let tab = app.tab(id) {
            switch tab.kind {
            case .request:
                if tab.spec.isGrpc {
                    if flags.on(.grpc) { GrpcTabView(tab: binding, session: app.grpcSession(id)) } else { FeatureOffView(feature: .grpc) }
                } else { RequestTabView(tab: binding) }
            case .environment(let e): EnvironmentEditor(environmentId: e)
            case .globals: GlobalsEditor()
            case .collection(let c): CollectionEditor(itemId: c)
            case .folder(let f): CollectionEditor(itemId: f)
            case .runner(let target): if flags.on(.runner) { RunnerView(targetId: target) } else { FeatureOffView(feature: .runner) }
            case .flow(let f): if flags.on(.flows) { FlowView(flowId: f, session: app.flowSession(f)) } else { FeatureOffView(feature: .flows) }
            case .example(let e): if flags.on(.examples) { ExampleView(exampleId: e) } else { FeatureOffView(feature: .examples) }
            case .mock(let c): if flags.on(.mockServer) { MockServerView(collectionId: c) } else { FeatureOffView(feature: .mockServer) }
            }
        } else {
            Color.clear
        }
    }

    /// Binding by id, so a closed tab never leaves a stale index behind.
    private var binding: Binding<RequestTab> {
        Binding(
            get: { app.tabs.first { $0.id == id } ?? RequestTab(id: id) },
            set: { new in if let i = app.tabs.firstIndex(where: { $0.id == id }), app.tabs[i] != new { app.tabs[i] = new } })
    }
}

// MARK: - Request tab: editor on top, response below

struct RequestTabView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var flags = FeatureFlags.shared
    @Binding var tab: RequestTab
    @UIState private var importError: String?

    /// Share of the height the request editor takes; the response gets the rest. Kept between launches.
    @AppStorage("requestSplit") private var split = 0.45
    @UIState private var dragStart: Double?

    var body: some View {
        GeometryReader { geo in
            let total = max(geo.size.height, 1)
            // Before the first response the request gets nearly all the height; after it, the saved split.
            let waiting = app.executions[tab.id] == nil && !app.runningTabs.contains(tab.id)
            let top = waiting ? max(200, total - 120) : min(max(200, total * split), max(200, total - 170))
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    breadcrumb
                    URLBar(tab: $tab, onImport: importCurl)
                    if let e = importError { Text(e).foregroundStyle(Brand.red).font(.caption) }
                    SectionBar(tab: $tab, docs: true)
                    section
                        .frame(maxHeight: .infinity)
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .frame(height: top)

                SplitHandle()
                    .opacity(waiting ? 0 : 1)
                    .allowsHitTesting(!waiting)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { v in
                            let start = dragStart ?? split
                            if dragStart == nil { dragStart = split }
                            split = min(0.8, max(0.2, start + v.translation.height / total))
                        }
                        .onEnded { _ in dragStart = nil })

                if let ex = app.executions[tab.id], !app.runningTabs.contains(tab.id), NetworkMode.isOfflineBlock(ex.error) {
                    OfflinePanel(reason: ex.error ?? "") { [weak app] in
                        NetworkModeController.shared.setOnline(true)
                        app?.send(tab.id)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                ResponseView(execution: app.executions[tab.id], running: app.runningTabs.contains(tab.id))
                    .compare { [weak app] in app?.compareTab = tab.id }
                    .savesExamples(blocker: app.exampleBlocker(tab.id)) { [weak app] name in app?.saveExample(tabId: tab.id, name: name) }
                    .id(app.executions[tab.id]?.id)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(maxHeight: .infinity)
                }
            }
        }
    }

    /// "Collection / Folder / Request" above the URL, as in Postman.
    @ViewBuilder
    private var breadcrumb: some View {
        HStack(spacing: 5) {
            if let s = tab.source, let c = app.workspace.collections.first(where: { $0.id == s.collectionId }) {
                let folders = c.path(to: s.requestId)?.folders.map(\.name) ?? []
                ForEach(Array(([c.name] + folders).enumerated()), id: \.offset) { _, n in
                    Text(n).foregroundStyle(.secondary)
                    Text("/").foregroundStyle(.tertiary)
                }
                Text(tab.name).fontWeight(.semibold)
            } else {
                Text(tab.name).fontWeight(.semibold)
            }
            if tab.isDirty {
                Circle().fill(Brand.accent).frame(width: 6, height: 6).help("Unsaved changes (⌘S)")
            }
            Spacer()
        }
        .font(.system(size: 12.5))
        .lineLimit(1)
    }

    @ViewBuilder
    private var section: some View {
        switch tab.editor {
        case .params: ParamsSection(spec: $tab.request)
        case .auth: AuthSection(auth: $tab.request.auth)
        case .headers: HeadersSection(spec: $tab.request)
        case .body: BodySection(body_: $tab.request.body, editable: true)
        case .scripts:
            if flags.on(.scripts) { ScriptsSection(scripts: $tab.scripts, pane_: $tab.scriptPane) } else { FeatureOffView(feature: .scripts) }
        case .settings: SettingsSection(settings: $tab.request.settings)
        case .docs: if flags.on(.docs) { RequestDocsSection(tab: tab) } else { FeatureOffView(feature: .docs) }
        }
    }

    /// A pasted curl replaces the request fields; scripts and name stay.
    private func importCurl(_ text: String) {
        do {
            let spec = try RequestSpec(pastedCurl: text)
            tab.spec = spec
            tab.editor = spec.body.mode != .none ? .body : (spec.params.isEmpty ? .headers : .params)
            importError = nil
        } catch {
            importError = "Could not parse curl: \(error.localizedDescription)"
        }
    }
}

/// The bar between request and response: drag it up or down.
struct SplitHandle: View {
    @UIState private var hover = false

    var body: some View {
        ZStack {
            Rectangle().fill(Palette.border).frame(height: 1)
            Capsule().fill(Color.secondary.opacity(hover ? 0.55 : 0.3)).frame(width: 36, height: 4)
        }
        .frame(height: 9)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { h in
            hover = h
            if h { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        .help("Drag to resize the response")
    }
}

// MARK: - Environment picker (top right)

struct EnvironmentPicker: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(app.workspace.activeEnvironment == nil ? Color.secondary.opacity(0.5) : Brand.green)
                .frame(width: 7, height: 7)
            Menu {
                Button { app.workspace.activeEnvironmentId = nil } label: {
                    if app.workspace.activeEnvironmentId == nil { Label("No Environment", systemImage: "checkmark") } else { Text("No Environment") }
                }
                Divider()
                ForEach(app.workspace.environments) { e in
                    Button { app.workspace.activeEnvironmentId = e.id } label: {
                        if app.workspace.activeEnvironmentId == e.id { Label(e.name, systemImage: "checkmark") } else { Text(e.name) }
                    }
                }
                Divider()
                Button("New Environment") { app.newEnvironment() }
            } label: {
                Text(app.workspace.activeEnvironment?.name ?? "No Environment").lineLimit(1).font(.system(size: 12))
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: 190)
            .fixedSize()
            .focusable(false)
            .focusEffectDisabled()
            .help("Active environment")
            Button { app.quickLookShown.toggle() } label: {
                Image(systemName: app.quickLookShown ? "eye.fill" : "eye")
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(app.quickLookShown ? Brand.accent : Palette.textSecondary)
            .focusable(false)
            .focusEffectDisabled()
            .help("Quick look: variables of the environment and globals")
            .popover(isPresented: $app.quickLookShown, arrowEdge: .bottom) { QuickLook().environmentObject(app) }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(Palette.page.opacity(0.7)))
    }
}

/// The eye's popover (as in Postman): every variable of the active environment and the globals, with Edit links.
struct QuickLook: View {
    @EnvironmentObject var app: AppModel
    @UIState private var reveal = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            section(title: app.workspace.activeEnvironment?.name ?? "No Environment",
                    icon: "slider.horizontal.3",
                    rows: app.workspace.activeEnvironment?.values,
                    empty: app.workspace.activeEnvironment == nil ? "No environment is selected" : "No variables yet") {
                if let id = app.workspace.activeEnvironmentId { app.open(.environment(id)) } else { app.newEnvironment() }
            }
            Rectangle().fill(Palette.border).frame(height: 1)
            section(title: "Globals", icon: "globe", rows: app.workspace.globals, empty: "No global variables") {
                app.open(.globals)
            }
            Toggle("Show secret values", isOn: $reveal)
                .toggleStyle(.checkbox)
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.textSecondary)
        }
        .padding(14)
        .frame(width: 420)
    }

    @ViewBuilder
    private func section(title: String, icon: String, rows: [EnvVariable]?, empty: String, edit: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon).foregroundStyle(Palette.textSecondary)
                Text(title).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(rows == nil ? "Add" : "Edit") {
                    app.quickLookShown = false
                    edit()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Brand.accent)
                .font(.system(size: 12, weight: .medium))
            }
            let list = (rows ?? []).filter { !$0.key.isEmpty }
            if list.isEmpty {
                Text(empty).font(.system(size: 12)).foregroundStyle(Palette.textTertiary)
            } else {
                VStack(spacing: 0) {
                    ForEach(list) { v in
                        HStack(spacing: 10) {
                            Text(v.key).font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.textSecondary)
                                .frame(width: 140, alignment: .leading).lineLimit(1)
                            Text(shown(v)).font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(v.type.isScript ? Brand.accent : Palette.text)
                                .lineLimit(1).truncationMode(.tail)
                                .textSelection(.enabled)
                            Spacer(minLength: 0)
                        }
                        .opacity(v.enabled ? 1 : 0.45)
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }

    private func shown(_ v: EnvVariable) -> String {
        switch v.type {
        case .secret: return reveal ? v.value : String(repeating: "•", count: min(max(v.value.count, 3), 12))
        case .preScript: return "{ } Pre-request Script"
        case .postScript: return "{ } Post-response Script"
        case .default: return v.value
        }
    }
}

// MARK: - Save a free request into a collection

struct SaveAsSheet: View {
    @EnvironmentObject var app: AppModel
    let tabId: UUID
    @UIState private var name = ""
    @UIState private var target: String = ""
    @UIState private var newCollection = ""

    private struct Place: Identifiable { let id: String; let title: String; let collection: UUID; let folder: UUID? }

    private var places: [Place] {
        app.workspace.collections.flatMap { c -> [Place] in
            var out = [Place(id: c.id.uuidString, title: c.name, collection: c.id, folder: nil)]
            func walk(_ items: [CollectionItem], _ prefix: String) {
                for case .folder(let f) in items {
                    out.append(Place(id: f.id.uuidString, title: prefix + " / " + f.name, collection: c.id, folder: f.id))
                    walk(f.items, prefix + " / " + f.name)
                }
            }
            walk(c.items, c.name)
            return out
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save Request").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            Text("Save to").font(.caption).foregroundStyle(.secondary)
            List(selection: $target) {
                ForEach(places) { p in
                    Label(p.title, systemImage: p.folder == nil ? "square.stack.3d.up" : "folder").tag(p.id)
                }
            }
            .frame(height: 200)
            .overlay { if places.isEmpty { Text("No collections yet: create one below").foregroundStyle(.secondary) } }
            HStack {
                TextField("Or a new collection", text: $newCollection).textFieldStyle(.roundedBorder)
            }
            HStack {
                Spacer()
                Button("Cancel") { app.saveAsTab = nil }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty
                              || (target.isEmpty && newCollection.trimmingCharacters(in: .whitespaces).isEmpty))
            }
        }
        .padding(16)
        .frame(width: 460)
        .onAppear {
            name = app.tab(tabId)?.name ?? ""
            target = places.first?.id ?? ""
        }
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        let nc = newCollection.trimmingCharacters(in: .whitespaces)
        if !nc.isEmpty {
            let id = app.newCollection(name: nc)
            app.renaming = nil
            app.save(tabId, as: n, collection: id, folder: nil)
        } else if let p = places.first(where: { $0.id == target }) {
            app.save(tabId, as: n, collection: p.collection, folder: p.folder)
        }
        app.saveAsTab = nil
    }
}
