import AppKit
import Foundation
import PostixCore
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case collections = "Collections", environments = "Environments", flows = "Flows", history = "History"
    var id: String { rawValue }
    var short: String {
        switch self {
        case .collections: return "Collections"
        case .environments: return "Environments"
        case .flows: return "Flows"
        case .history: return "History"
        }
    }

    var icon: String {
        switch self {
        case .collections: return "square.stack.3d.up"
        case .environments: return "slider.horizontal.3"
        case .flows: return "point.3.connected.trianglepath.dotted"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

/// The whole app's state: workspace (collections, environments, globals), tabs, history, sending.
@MainActor
final class AppModel: ObservableObject {
    @Published var workspace: Workspace {
        didSet {
            guard workspace != oldValue else { return }
            if workspace.activeEnvironmentId != oldValue.activeEnvironmentId {
                Log.info("environment", "Active environment: \(workspace.activeEnvironment?.name ?? "No Environment")")
            }
            scheduleWorkspaceSave()
        }
    }
    @Published var tabs: [RequestTab] { didSet { scheduleTabsSave() } }
    @Published var selectedId: UUID { didSet { scheduleTabsSave() } }
    @Published var groups: [TabGroup] { didSet { scheduleTabsSave() } }
    @Published var history: [HistoryItem] = []
    @Published var executions: [UUID: Execution] = [:]
    @Published var runningTabs: Set<UUID> = []
    @Published var sidebar = SidebarSection.collections
    /// Files that couldn't be read at launch, and save errors.
    @Published var problems: [String] = []
    /// Sidebar item to start renaming (set after "New …").
    @Published var renaming: UUID?
    /// The eye's popover next to the environment picker.
    @Published var quickLookShown = false
    /// Tab asking where to save (⌘S on a request that isn't in a collection).
    @Published var saveAsTab: UUID?
    /// ⌘K search over everything.
    @Published var searchOpen = false
    /// The tab whose response is being compared (Compare with…).
    @Published var compareTab: UUID?
    /// The response a tab showed before its latest one, to compare with.
    var previousExecutions: [UUID: Execution] = [:]
    /// The "Report a bug" window.
    @Published var bugReportOpen = false
    /// The window shows nothing until Touch ID / the Mac password (AppLock).
    @Published var locked = false
    @Published var lockMessage: String?

    func lock() {
        guard AppLock.enabled || isPreview, !locked else { return }
        locked = true
        lockMessage = nil
        saveAsTab = nil; bugReportOpen = false; quickLookShown = false; searchOpen = false; compareTab = nil
        Log.info("app", "Locked")
    }

    /// Settings → Features → "Encrypt data files": every file is rewritten at once in the new form.
    func setEncryptFiles(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Features.encryptFilesKey)
        guard workspaceStore != nil else { return }
        workspaceSave?.cancel(); tabsSave?.cancel()
        let store = WorkspaceStore()
        _ = io.sync { store.load() }   // reads both forms; rewrites anything not in the chosen one
        workspaceStore = store
        let ws = workspace, file = TabsFile(tabs: tabs, selected: selectedId, groups: groups)
        io.async {
            do { try store.save(ws); try TabStore.save(file) } catch { Log.error("store", "Could not rewrite the data files: \(error.localizedDescription)") }
            Log.info("store", on ? "Data files encrypted (Settings)" : "Data files written plain (Settings)")
        }
    }

    func unlock() { locked = false; lockMessage = nil; Log.info("app", "Unlocked") }
    /// The last issue link made (for the UI check; the real app opens it in the browser).
    var lastBugReportURL: URL?
    /// A window for checks and previews: never opens the browser or touches the user's files.
    var isPreview: Bool { workspaceStore == nil }
    /// Cookies kept between requests (pm.cookies, the Cookie header). Previews and checks get their own, in memory.
    lazy var cookieJar: CookieJar = isPreview ? CookieJar() : .app

    let transport: HTTPTransport
    private var workspaceStore: WorkspaceStore?
    private let historyStore: HistoryStore?
    private var tasks: [UUID: (token: UUID, task: Task<Void, Never>)] = [:]
    /// Collection Runner state per runner tab (survives switching tabs).
    private var runnerStates: [UUID: RunnerState] = [:]
    /// Flow runs per flow (survive switching tabs).
    private var flowSessions: [UUID: FlowSession] = [:]
    private var workspaceSave: DispatchWorkItem?
    private var tabsSave: DispatchWorkItem?
    private var historySave: DispatchWorkItem?
    private let io = DispatchQueue(label: "postix.save")
    /// False until history.json has been read (see init).
    private var historyLoaded = true

    init(transport: HTTPTransport = URLSessionTransport()) {
        self.transport = transport
        let ws = WorkspaceStore()
        workspaceStore = ws
        historyStore = HistoryStore.app()
        // OAuth 2.0 tokens: their own file, always encrypted with the app's Keychain key.
        OAuthTokenStore.shared = OAuthTokenStore(file: WorkspaceStore.defaultDirectory.appendingPathComponent("oauth-tokens.bin"), key: DataKey.app)
        let (loaded, problems) = ws.load()
        workspace = loaded
        self.problems = problems
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        Log.info("app", "Postix \(version) started: \(loaded.collections.count) collections, \(loaded.environments.count) environments, data in \(ws.directory.path)")
        for p in problems { Log.error("store", p) }
        // History is read in the background: the window opens at once, sends made meanwhile go on top of it.
        history = []
        historyLoaded = false
        if AppLock.enabled { locked = true }
        let tabsFile = TabStore.load()
        if let f = tabsFile, !f.tabs.isEmpty {
            tabs = f.tabs
            groups = f.groups ?? []
            selectedId = f.selected.flatMap { s in f.tabs.contains { $0.id == s } ? s : nil } ?? f.tabs[0].id
        } else {
            let t = RequestTab()
            tabs = [t]; groups = []; selectedId = t.id
        }
        if workspace.collections.isEmpty && workspace.environments.isEmpty && tabsFile == nil { addStarterContent() }
        renameRussianStarter()
        AppLock.watch(self)
        if let store = historyStore {
            io.async { [weak self] in
                let loaded = store.load()
                DispatchQueue.main.async {
                    guard let self else { return }
                    let fresh = self.history
                    self.history = HistoryStore.slimmed(Array((fresh + loaded).prefix(store.limit)))
                    self.historyLoaded = true
                    if !fresh.isEmpty { self.scheduleHistorySave() }
                }
            }
        }
    }

    /// For previews and tests: nothing is read or written.
    init(preview workspace: Workspace, tabs: [RequestTab], selected: UUID? = nil, history: [HistoryItem] = [],
         executions: [UUID: Execution] = [:], transport: HTTPTransport = URLSessionTransport()) {
        self.transport = transport
        workspaceStore = nil
        historyStore = nil
        self.workspace = workspace
        let list = tabs.isEmpty ? [RequestTab()] : tabs
        self.tabs = list
        groups = []
        selectedId = selected ?? list[0].id
        self.history = history
        self.executions = executions
    }

    /// The first versions created their sample in Russian; only those exact names are renamed, nothing else is touched.
    private func renameRussianStarter() {
        for ci in workspace.collections.indices where workspace.collections[ci].name == "Моя коллекция" {
            workspace.collections[ci].name = "My Collection"
            for r in workspace.collections[ci].allRequests where r.name == "Пример GET" {
                workspace.collections[ci].update(r.id) { item in
                    if case .request(var req) = item { req.name = "Sample GET"; item = .request(req) }
                }
                for i in tabs.indices where tabs[i].source?.requestId == r.id {
                    tabs[i].customName = "Sample GET"
                    tabs[i].saved?.name = "Sample GET"
                }
            }
            Log.info("store", "Renamed the Russian sample collection to My Collection")
        }
    }

    private func addStarterContent() {
        var req = SavedRequest(name: "Sample GET", spec: (try? RequestSpec(curl: "curl '{{base}}/get?hello=postix'")) ?? RequestSpec())
        req.scripts.post = "pm.test(\"Status code is 200\", () => pm.response.to.have.status(200));"
        let coll = RequestCollection(name: "My Collection", items: [.request(req)])
        let env = RequestEnvironment(name: "Dev", values: [EnvVariable("base", "https://httpbin.org")])
        workspace.collections = [coll]
        workspace.environments = [env]
        workspace.activeEnvironmentId = env.id
    }

    var selectedIndex: Int? { tabs.firstIndex { $0.id == selectedId } }

    func tab(_ id: UUID) -> RequestTab? { tabs.first { $0.id == id } }

    func updateTab(_ id: UUID, _ change: (inout RequestTab) -> Void) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        change(&tabs[i])
    }

    // MARK: Sending

    /// Sends a request tab: environment → collection → folders → this tab's scripts, then {{variables}}.
    /// The variables Send sees for a tab: globals, the active environment, the tab's collection.
    func variableStore(for tab: RequestTab?) -> VariableStore {
        let store = VariableStore()
        store.replaceAll(.globals, workspace.globalValues)
        if let env = workspace.activeEnvironment { store.replaceAll(.environment, env.dictionary) }
        if let s = tab?.source, let c = workspace.collections.first(where: { $0.id == s.collectionId }) { store.replaceAll(.collection, c.variableValues) }
        return store
    }

    // MARK: OAuth 2.0

    /// The auth settings of the selected tab with {{variables}} filled in.
    func resolvedAuth(_ auth: RequestAuth) -> RequestAuth {
        let store = variableStore(for: tab(selectedId))
        return OAuth2.resolved(auth) { store.replaceIn($0) }
    }

    func oauthToken(_ auth: RequestAuth) -> OAuthToken? { OAuthTokenStore.shared.token(for: OAuth2.tokenKey(resolvedAuth(auth))) }

    func clearOAuthToken(_ auth: RequestAuth) {
        OAuthTokenStore.shared.set(nil, for: OAuth2.tokenKey(resolvedAuth(auth)))
        objectWillChange.send()
        Log.info("oauth", "Token cleared")
    }

    /// "Get New Access Token": the browser for the authorization code grant, a direct request for the others.
    func getNewAccessToken(_ auth: RequestAuth) async throws -> OAuthToken {
        let a = resolvedAuth(auth)
        let insecure = tab(selectedId).map { !$0.spec.settings.verifySSL } ?? false
        let t: OAuthToken
        if a.oauthGrant == .authorizationCode {
            let code = try await OAuthBrowser.signIn(a)
            t = try await OAuth2.fetch(a, .grant(code: code.code, verifier: code.verifier), transport: transport, store: .shared, insecure: insecure)
        } else {
            t = try await OAuth2.fetch(a, .grant(code: nil, verifier: nil), transport: transport, store: .shared, insecure: insecure)
        }
        objectWillChange.send()
        return t
    }

    func send(_ tabId: UUID) {
        guard let tab = tab(tabId), tab.kind == .request else { return }
        cancel(tabId, report: false)
        let store = VariableStore()
        store.replaceAll(.globals, workspace.globalValues)
        let env = workspace.activeEnvironment
        if let env { store.replaceAll(.environment, env.dictionary) }
        var chain = env?.scriptChain ?? []
        var location = [tab.name]
        let collection = tab.source.flatMap { s in workspace.collections.first { $0.id == s.collectionId } }
        if let collection, let s = tab.source, let path = collection.path(to: s.requestId) {
            store.replaceAll(.collection, collection.variableValues)
            chain += [collection.scripts] + path.folders.map(\.scripts)
            location = [collection.name] + path.folders.map(\.name) + [tab.name]
        }
        chain.append(tab.scripts)
        let input = RequestRunner.Input(spec: tab.spec, scripts: chain,
                                        context: .init(requestName: tab.name, environmentName: env?.name, location: location))
        let runner = RequestRunner(store: store, transport: transport)
        runner.cookieJar = Feature.cookieJar.isOn ? cookieJar : nil   // off: the jar file is never read or written
        let token = UUID()
        runningTabs.insert(tabId)
        Log.debug("http", "Send \(tab.spec.method) \(Redact.url(tab.spec.url)) (\(location.joined(separator: " / ")), environment: \(env?.name ?? "none"))")
        let task = Task { [weak self] in
            let ex = await runner.run(input)
            guard let self, self.tasks[tabId]?.token == token else { return }
            self.finished(tabId, tab: tab, execution: ex, store: store, collectionId: collection?.id)
        }
        tasks[tabId] = (token, task)
    }

    private func finished(_ tabId: UUID, tab: RequestTab, execution ex: Execution, store: VariableStore, collectionId: UUID?) {
        tasks[tabId] = nil
        Self.log(ex, name: tab.name)
        runningTabs.remove(tabId)
        if Feature.compare.isOn, let old = executions[tabId], old.response != nil { previousExecutions[tabId] = old }
        executions[tabId] = ex
        // What scripts changed goes back into the tables.
        var ws = workspace
        if let id = ws.activeEnvironmentId, let i = ws.environments.firstIndex(where: { $0.id == id }) {
            ws.environments[i].update(from: store.all(.environment))
        }
        var globals = RequestEnvironment(name: "", values: ws.globals)
        globals.update(from: store.all(.globals))
        ws.globals = globals.values
        if let cid = collectionId, let ci = ws.collections.firstIndex(where: { $0.id == cid }) {
            let vars = store.all(.collection)
            var rows = ws.collections[ci].variables.filter { !$0.enabled || vars[$0.key] != nil }
            for i in rows.indices where rows[i].enabled { rows[i].value = vars[rows[i].key] ?? rows[i].value }
            for key in vars.keys.sorted() where !rows.contains(where: { $0.key == key }) { rows.append(KV(key, vars[key]!)) }
            ws.collections[ci].variables = rows
        }
        workspace = ws
        if ex.sent != nil || ex.error != nil {
            history = HistoryStore.adding(HistoryItem(name: tab.name, spec: tab.spec, scripts: tab.scripts, execution: ex,
                                                      collectionId: tab.source?.collectionId, requestId: tab.source?.requestId),
                                          to: history, limit: historyStore?.limit ?? 2000)
            scheduleHistorySave()
        }
    }

    func cancel(_ tabId: UUID, report: Bool = true) {
        guard let t = tasks.removeValue(forKey: tabId) else { return }
        t.task.cancel()
        Log.info("http", "Cancelled: \(tab(tabId)?.name ?? "request")")
        runningTabs.remove(tabId)
        if report { var ex = Execution(); ex.error = "Request cancelled"; executions[tabId] = ex }
    }

    func cancelAll() {
        for id in Array(tasks.keys) { cancel(id, report: false) }
        runnerStates.values.forEach { $0.stop() }
        flowSessions.values.forEach { $0.stop() }
    }

    /// One line per sent request: what went out, what came back, tests; errors at error level.
    nonisolated static func log(_ ex: Execution, name: String) {
        let target = ex.sent.map { "\($0.method) \(Redact.url($0.url))" } ?? name
        if let r = ex.response {
            var line = "\(target) → \(r.status) (\(Int(r.durationMs)) ms, \(r.body.count) B)"
            if !ex.tests.isEmpty || ex.scriptError != nil { line += ", tests \(ex.passed) passed / \(ex.failed) failed" }
            Log.info("http", line)
        } else if ex.skipped {
            Log.info("http", "\(target) skipped by pm.execution.skipRequest()")
        } else if let e = ex.error {
            Log.error("http", "\(target) failed: \(e)")
        }
        if let e = ex.scriptError { Log.error("script", "\(name): Post-response script error: \(e)") }
        // console.log text may hold tokens: the log keeps only how many lines there were.
        if !ex.logs.isEmpty { Log.debug("console", "\(name): \(ex.logs.count) console line(s)") }
    }

    // MARK: Opening things in tabs

    /// A request from a collection: its tab if already open, otherwise a new one.
    func open(request id: UUID, in collectionId: UUID) {
        if let t = tabs.first(where: { $0.source?.requestId == id }) { return select(t.id) }
        guard let coll = workspace.collections.first(where: { $0.id == collectionId }),
              case .request(let r)? = coll.item(id) else { return }
        var t = RequestTab()
        t.customName = r.name
        t.spec = r.spec
        t.scripts = r.scripts
        t.source = .init(collectionId: collectionId, requestId: id)
        t.editor = r.spec.body.mode != .none ? .body : .params
        t.markSaved()
        placeNewTab(t)
    }

    /// Environment, globals, collection/folder settings, runner: one tab each.
    func open(_ kind: TabKind) {
        if let t = tabs.first(where: { $0.kind == kind }) { return select(t.id) }
        var t = RequestTab()
        t.kind = kind
        placeNewTab(t)
    }

    /// Replaces the selected tab if it's an untouched empty request (as Postman's preview tab), else adds one.
    private func placeNewTab(_ t: RequestTab) {
        if let i = selectedIndex, tabs[i].kind == .request, tabs[i].isEmpty, executions[tabs[i].id] == nil {
            var t = t
            t.groupId = tabs[i].groupId
            tabs[i] = t
        } else if let i = selectedIndex {
            var t = t
            t.groupId = tabs[i].groupId
            tabs.insert(t, at: i + 1)
        } else {
            tabs.append(t)
        }
        selectedId = t.id
    }

    func openHistory(_ item: HistoryItem) {
        var t = RequestTab()
        t.customName = item.name
        t.spec = item.spec
        t.scripts = item.scripts
        t.editor = item.spec.body.mode != .none ? .body : .params
        placeNewTab(t)
        executions[t.id] = item.execution
    }

    /// Title and icon for a tab that isn't a request.
    func title(_ tab: RequestTab) -> String {
        switch tab.kind {
        case .request: return tab.title
        case .environment(let id): return workspace.environments.first { $0.id == id }?.name ?? "Environment"
        case .globals: return "Globals"
        case .collection(let id): return workspace.collections.first { $0.id == id }?.name ?? "Collection"
        case .folder(let id): return workspace.collection(containing: id)?.item(id)?.name ?? "Folder"
        case .flow(let id): return workspace.flows.first { $0.id == id }?.name ?? "Flow"
        case .example(let id): return workspace.example(id)?.example.name ?? "Example"
        case .mock(let id): return "Mock · " + (workspace.collections.first { $0.id == id }?.name ?? "")
        case .runner(let id):
            let name = workspace.collections.first { $0.id == id }?.name ?? workspace.collection(containing: id)?.item(id)?.name ?? ""
            return "Runner · " + name
        }
    }

    func icon(_ tab: RequestTab) -> String? {
        switch tab.kind {
        case .request: return nil
        case .environment, .globals: return "slider.horizontal.3"
        case .collection: return "square.stack.3d.up"
        case .folder: return "folder"
        case .runner: return "play.circle"
        case .flow: return "point.3.connected.trianglepath.dotted"
        case .example: return "text.bubble"
        case .mock: return "server.rack"
        }
    }

    /// Tabs whose subject was deleted are closed.
    func closeOrphanTabs() {
        let ws = workspace
        let gone = tabs.filter { t in
            switch t.kind {
            case .request: return false
            case .environment(let id): return !ws.environments.contains { $0.id == id }
            case .globals: return false
            case .collection(let id): return !ws.collections.contains { $0.id == id }
            case .folder(let id): return ws.collection(containing: id) == nil
            case .runner(let id): return !ws.collections.contains { $0.id == id } && ws.collection(containing: id) == nil
            case .flow(let id): return !ws.flows.contains { $0.id == id }
            case .example(let id): return ws.example(id) == nil
            case .mock(let id): return !ws.collections.contains { $0.id == id }
            }
        }
        for t in gone { closeTab(t.id) }
        // Requests whose saved copy was deleted keep their content but become unsaved.
        for i in tabs.indices {
            if let s = tabs[i].source, ws.collections.first(where: { $0.id == s.collectionId })?.item(s.requestId) == nil {
                tabs[i].source = nil
                tabs[i].saved = nil
            }
        }
    }

    /// ⌘W: closes at once, or asks first when something would be lost.
    func requestClose(_ id: UUID) {
        guard let t = tab(id) else { return }
        let unsaved = t.source == nil ? !t.isEmpty : t.isDirty
        guard unsaved else { return closeTab(id) }
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(t.name)”?"
        alert.informativeText = t.source == nil ? "This request isn't saved to a collection." : "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if t.source == nil { saveAsTab = id } else { save(id); closeTab(id) }
        case .alertThirdButtonReturn: closeTab(id)
        default: break
        }
    }

    // MARK: Saving a request tab

    /// ⌘S: into its collection, or ask where.
    func save(_ tabId: UUID) {
        guard let tab = tab(tabId), tab.kind == .request else { return }
        guard let s = tab.source, let ci = workspace.collections.firstIndex(where: { $0.id == s.collectionId }),
              workspace.collections[ci].item(s.requestId) != nil else { saveAsTab = tabId; return }
        workspace.collections[ci].update(s.requestId) { item in
            guard case .request(var r) = item else { return }
            r.spec = tab.spec
            r.scripts = tab.scripts
            if let n = tab.customName?.trimmingCharacters(in: .whitespaces), !n.isEmpty { r.name = n }
            item = .request(r)
        }
        updateTab(tabId) { $0.markSaved() }
        Log.info("collections", "Saved \"\(tab.name)\"")
    }

    /// Saves a tab as a new request in a collection (and folder).
    func save(_ tabId: UUID, as name: String, collection collectionId: UUID, folder folderId: UUID?) {
        guard let tab = tab(tabId), let ci = workspace.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        let r = SavedRequest(name: name, spec: tab.spec, scripts: tab.scripts)
        workspace.collections[ci].insert(.request(r), into: folderId, at: nil)
        Log.info("collections", "Saved \"\(name)\" into \"\(workspace.collections[ci].name)\"")
        updateTab(tabId) {
            $0.customName = name
            $0.source = .init(collectionId: collectionId, requestId: r.id)
            $0.markSaved()
        }
    }

    // MARK: Collections

    @discardableResult
    func newCollection(name: String = "New Collection") -> UUID {
        let c = RequestCollection(name: name)
        workspace.collections.append(c)
        Log.info("collections", "New collection \"\(name)\"")
        renaming = c.id
        sidebar = .collections
        return c.id
    }

    /// Adds a request to a collection or folder and opens it.
    func newRequest(in collectionId: UUID, folder folderId: UUID?) {
        guard let ci = workspace.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        let r = SavedRequest(name: "New Request", spec: RequestSpec())
        workspace.collections[ci].insert(.request(r), into: folderId, at: nil)
        open(request: r.id, in: collectionId)
        renaming = r.id
    }

    func newFolder(in collectionId: UUID, folder folderId: UUID?) {
        guard let ci = workspace.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        let f = Folder(name: "New Folder")
        workspace.collections[ci].insert(.folder(f), into: folderId, at: nil)
        renaming = f.id
    }

    /// Renames a collection or an item inside one; open tabs follow.
    func rename(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        Log.debug("collections", "Rename → \"\(n)\"")
        if workspace.flows.contains(where: { $0.id == id }) { renameFlow(id, to: n); return }
        if renameExample(id, to: n) { return }
        if let ci = workspace.collections.firstIndex(where: { $0.id == id }) { workspace.collections[ci].name = n; return }
        if let ei = workspace.environments.firstIndex(where: { $0.id == id }) { workspace.environments[ei].name = n; return }
        guard let ci = workspace.collections.firstIndex(where: { $0.item(id) != nil }) else { return }
        workspace.collections[ci].update(id) { item in
            switch item {
            case .request(var r): r.name = n; item = .request(r)
            case .folder(var f): f.name = n; item = .folder(f)
            }
        }
        for i in tabs.indices where tabs[i].source?.requestId == id {
            tabs[i].customName = n
            tabs[i].saved?.name = n
        }
    }

    func duplicateItem(_ id: UUID) {
        if let ci = workspace.collections.firstIndex(where: { $0.id == id }) {
            var c = workspace.collections[ci]
            c.id = UUID()
            c.name += " Copy"
            func fresh(_ it: CollectionItem) -> CollectionItem {
                switch it {
                case .request(var r): r.id = UUID(); r.examples = r.examples.map { var e = $0; e.id = UUID(); return e }; return .request(r)
                case .folder(var f): f.id = UUID(); f.items = f.items.map(fresh); return .folder(f)
                }
            }
            c.items = c.items.map(fresh)
            workspace.collections.insert(c, at: ci + 1)
            return
        }
        guard let ci = workspace.collections.firstIndex(where: { $0.item(id) != nil }) else { return }
        _ = workspace.collections[ci].duplicate(id)
    }

    func deleteItem(_ id: UUID) {
        let name = workspace.collections.first { $0.id == id }?.name ?? workspace.collection(containing: id)?.item(id)?.name ?? "?"
        Log.info("collections", "Deleted \"\(name)\"")
        if workspace.collections.contains(where: { $0.id == id }) {
            workspace.collections.removeAll { $0.id == id }
        } else if let ci = workspace.collections.firstIndex(where: { $0.item(id) != nil }) {
            workspace.collections[ci].remove(id)
        }
        closeOrphanTabs()
    }

    /// Drag and drop in the sidebar: an item into a folder or collection (nil folder = the collection's top level).
    func moveItem(_ id: UUID, toCollection targetCollection: UUID, folder: UUID?, at index: Int?) {
        guard let from = workspace.collections.firstIndex(where: { $0.item(id) != nil }),
              let to = workspace.collections.firstIndex(where: { $0.id == targetCollection }) else { return }
        if from == to {
            workspace.collections[from].move(id, into: folder, at: index)
            return
        }
        // To another collection: take it out here, put it in there; open tabs follow it.
        guard let item = workspace.collections[from].remove(id) else { return }
        workspace.collections[to].insert(item, into: folder, at: index)
        let moved = Set(RequestCollection(name: "", items: [item]).allRequests.map(\.id))
        for i in tabs.indices where tabs[i].source.map({ moved.contains($0.requestId) }) ?? false {
            tabs[i].source?.collectionId = targetCollection
        }
    }

    func updateCollection(_ id: UUID, _ change: (inout RequestCollection) -> Void) {
        guard let ci = workspace.collections.firstIndex(where: { $0.id == id }) else { return }
        change(&workspace.collections[ci])
    }

    // MARK: Environments

    @discardableResult
    func newEnvironment(name: String = "New Environment") -> UUID {
        let e = RequestEnvironment(name: name)
        workspace.environments.append(e)
        Log.info("environment", "New environment \"\(name)\"")
        open(.environment(e.id))
        renaming = e.id
        sidebar = .environments
        return e.id
    }

    func duplicateEnvironment(_ id: UUID) {
        guard let i = workspace.environments.firstIndex(where: { $0.id == id }) else { return }
        var e = workspace.environments[i]
        e.id = UUID()
        e.name += " Copy"
        e.values = e.values.map { var v = $0; v.id = UUID(); return v }
        workspace.environments.insert(e, at: i + 1)
    }

    func deleteEnvironment(_ id: UUID) {
        Log.info("environment", "Deleted environment \"\(workspace.environments.first { $0.id == id }?.name ?? "?")\"")
        workspace.environments.removeAll { $0.id == id }
        if workspace.activeEnvironmentId == id { workspace.activeEnvironmentId = nil }
        closeOrphanTabs()
    }

    func updateEnvironment(_ id: UUID, _ change: (inout RequestEnvironment) -> Void) {
        guard let i = workspace.environments.firstIndex(where: { $0.id == id }) else { return }
        change(&workspace.environments[i])
    }

    // MARK: Flows

    @discardableResult
    func newFlow(name: String = "New Flow") -> UUID {
        let f = Flow(name: name)
        workspace.flows.append(f)
        sidebar = .flows
        open(.flow(f.id))
        renaming = f.id
        Log.info("flows", "New flow \"\(name)\"")
        return f.id
    }

    func renameFlow(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        updateFlow(id) { $0.name = n }
    }

    func duplicateFlow(_ id: UUID) {
        guard let i = workspace.flows.firstIndex(where: { $0.id == id }) else { return }
        var f = workspace.flows[i]
        f.id = UUID()
        f.name += " Copy"
        f.steps = f.steps.map { var s = $0; s.id = UUID(); s.extracts = s.extracts.map { var x = $0; x.id = UUID(); return x }; return s }
        workspace.flows.insert(f, at: i + 1)
    }

    func deleteFlow(_ id: UUID) {
        Log.info("flows", "Deleted flow \"\(workspace.flows.first { $0.id == id }?.name ?? "?")\"")
        flowSessions.removeValue(forKey: id)?.stop()
        workspace.flows.removeAll { $0.id == id }
        closeOrphanTabs()
    }

    func updateFlow(_ id: UUID, _ change: (inout Flow) -> Void) {
        guard let i = workspace.flows.firstIndex(where: { $0.id == id }) else { return }
        change(&workspace.flows[i])
    }

    /// A copy of a collection request as a new step (before `index`, or at the end).
    @discardableResult
    func addStep(fromRequest requestId: UUID, to flowId: UUID, at index: Int? = nil) -> UUID? {
        guard let coll = workspace.collection(containing: requestId), case .request(let r)? = coll.item(requestId) else { return nil }
        let step = Flow.step(from: r, in: coll)
        updateFlow(flowId) { f in f.steps.insert(step, at: min(index ?? f.steps.count, f.steps.count)) }
        return step.id
    }

    /// Pulls the current version of the step's collection request; the step's extracts stay. Nil when done, else why not.
    func updateStepFromCollection(flowId: UUID, stepId: UUID) -> String? {
        guard let step = workspace.flows.first(where: { $0.id == flowId })?.steps.first(where: { $0.id == stepId }) else { return "Step not found" }
        guard let src = step.source else { return "This step wasn't taken from a collection" }
        guard let coll = workspace.collections.first(where: { $0.id == src.collectionId }), case .request(let r)? = coll.item(src.requestId) else {
            return "The request \(src.path) no longer exists"
        }
        let fresh = Flow.step(from: r, in: coll)
        updateFlow(flowId) { f in
            guard let i = f.steps.firstIndex(where: { $0.id == stepId }) else { return }
            f.steps[i].spec = fresh.spec
            f.steps[i].scripts = fresh.scripts
            f.steps[i].source = fresh.source
        }
        return nil
    }

    /// Where {{name}} comes from for the selected tab, read fresh (hover card): flow values → environment → collection → globals.
    // MARK: Adding variables (hover "Add variable…", right-click "Set as Variable…")

    /// Where a new variable can go for the open tab: the active environment, its collection, Globals.
    func variableTargets() -> [(VariableTarget, String)] {
        var r: [(VariableTarget, String)] = []
        if let env = workspace.activeEnvironment { r.append((.environment(env.id), "Environment · \(env.name)")) }
        if let src = tab(selectedId)?.source, let c = workspace.collections.first(where: { $0.id == src.collectionId }) {
            r.append((.collection(c.id), "Collection · \(c.name)"))
        }
        r.append((.globals, "Globals"))
        return r
    }

    /// Sets `name` to `value` there: an existing row with that name is updated, otherwise a row is added.
    func setVariable(_ name: String, _ value: String, in target: VariableTarget) {
        var ws = workspace
        switch target {
        case .environment(let id):
            guard let i = ws.environments.firstIndex(where: { $0.id == id }) else { return }
            if let j = ws.environments[i].values.firstIndex(where: { $0.key == name }) { ws.environments[i].values[j].value = value; ws.environments[i].values[j].enabled = true }
            else { ws.environments[i].values.append(EnvVariable(name, value)) }
        case .collection(let id):
            guard let i = ws.collections.firstIndex(where: { $0.id == id }) else { return }
            if let j = ws.collections[i].variables.firstIndex(where: { $0.key == name }) { ws.collections[i].variables[j].value = value; ws.collections[i].variables[j].enabled = true }
            else { ws.collections[i].variables.append(KV(name, value)) }
        case .globals:
            if let j = ws.globals.firstIndex(where: { $0.key == name }) { ws.globals[j].value = value; ws.globals[j].enabled = true }
            else { ws.globals.append(EnvVariable(name, value)) }
        }
        workspace = ws
        Log.info("variables", "Variable added or updated (\(String(describing: target).prefix(11)))")
    }

    /// Hovering an undefined {{name}} → "Add variable…".
    func addUndefinedVariable(_ name: String) {
        guard let a = AddVariable.ask("Add variable", name, "", variableTargets()) else { return }
        setVariable(a.name, a.value, in: a.target)
    }

    /// The selected text becomes a variable's value and is replaced by {{name}}.
    func setAsVariable(in tv: NSTextView) {
        let sel = tv.selectedRange()
        let text = tv.string as NSString
        guard sel.length > 0, NSMaxRange(sel) <= text.length else { return }
        let value = text.substring(with: sel)
        let suggested = VariableHint.suggestName(before: text.substring(to: sel.location))
        guard let a = AddVariable.ask("Set as variable", suggested, value, variableTargets()) else { return }
        setVariable(a.name, a.value, in: a.target)
        tv.window?.makeFirstResponder(tv)
        tv.insertText("{{\(a.name)}}", replacementRange: sel)
    }

    func variableInfo(_ name: String) -> VariableInfo {
        var layers: [VariableHint.Layer] = []
        let tab = tab(selectedId)
        if case .flow(let fid)? = tab?.kind, let s = flowSessions[fid] {
            layers.append(.init("Flow", s.values.map { EnvVariable($0.key, $0.value) }))
        }
        if let env = workspace.activeEnvironment { layers.append(.init("Environment · \(env.name)", env.values)) }
        if let src = tab?.source, let c = workspace.collections.first(where: { $0.id == src.collectionId }) {
            layers.append(.init("Collection · \(c.name)", c.variables.map { EnvVariable($0.key, $0.value, enabled: $0.enabled) }))
        }
        layers.append(.init("Globals", workspace.globals))
        return VariableHint.info(name, layers: layers)
    }

    func flowSession(_ flowId: UUID) -> FlowSession {
        if let s = flowSessions[flowId] { return s }
        let s = FlowSession(flowId: flowId, app: self)
        flowSessions[flowId] = s
        return s
    }

    /// After a flow step: what scripts changed in the environment and globals, and a History entry.
    func flowStepFinished(_ r: FlowStepResult, flow: Flow, runner: FlowRunner) {
        let name = "\(flow.name) / \(flow.steps.first { $0.id == r.stepId }?.name ?? "step")"
        Self.log(r.execution, name: name)
        if let p = r.problem { Log.error("flows", "\(name): \(p)") }
        var ws = workspace
        if let env = runner.environment, let i = ws.environments.firstIndex(where: { $0.id == env.id }) {
            ws.environments[i].update(from: env.dictionary)
        }
        var g = RequestEnvironment(name: "", values: ws.globals)
        g.update(from: runner.globals)
        ws.globals = g.values
        workspace = ws
        if let step = flow.steps.first(where: { $0.id == r.stepId }), r.execution.sent != nil || r.execution.error != nil {
            history = HistoryStore.adding(HistoryItem(name: name, spec: step.spec, scripts: step.scripts, execution: r.execution),
                                          to: history, limit: historyStore?.limit ?? 2000)
            scheduleHistorySave()
        }
    }

    // MARK: Runner

    func runnerState(for tabId: UUID) -> RunnerState {
        if let r = runnerStates[tabId] { return r }
        let r = RunnerState()
        runnerStates[tabId] = r
        return r
    }

    func dropRunner(_ tabId: UUID) {
        runnerStates.removeValue(forKey: tabId)?.stop()
    }

    /// What a finished run changed in the environment and globals.
    func apply(_ summary: RunSummary) {
        Log.info("runner", "Run finished: \(summary.total) requests, tests \(summary.passed) passed / \(summary.failed) failed, \(summary.errors) errors, \(Int(summary.durationMs)) ms\(summary.cancelled ? ", stopped" : "")")
        if let env = summary.environment, let i = workspace.environments.firstIndex(where: { $0.id == env.id }) {
            workspace.environments[i].values = env.values
        }
        var g = RequestEnvironment(name: "", values: workspace.globals)
        g.update(from: summary.globals)
        workspace.globals = g.values
    }

    // MARK: History

    func clearHistory() { history = []; scheduleHistorySave(); Log.info("history", "History cleared") }

    func deleteHistory(_ id: UUID) { history.removeAll { $0.id == id }; scheduleHistorySave() }

    // MARK: Saving to disk (half a second after the last change, off the main thread)

    private func scheduleWorkspaceSave() {
        guard let store = workspaceStore else { return }
        workspaceSave?.cancel()
        let ws = workspace
        let work = DispatchWorkItem { [weak self] in
            do { try store.save(ws) } catch {
                let msg = "Could not save: \(error.localizedDescription)"
                Log.error("store", msg)
                DispatchQueue.main.async { if self?.problems.contains(msg) == false { self?.problems.append(msg) } }
            }
        }
        workspaceSave = work
        io.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func scheduleTabsSave() {
        guard workspaceStore != nil else { return }
        tabsSave?.cancel()
        let file = TabsFile(tabs: tabs, selected: selectedId, groups: groups)
        let work = DispatchWorkItem {
            do { try TabStore.save(file) } catch { Log.error("store", "Could not save tabs: \(error.localizedDescription)") }
        }
        tabsSave = work
        io.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func scheduleHistorySave() {
        guard let store = historyStore, historyLoaded else { return }   // never overwrite the file before it was read
        historySave?.cancel()
        let items = history
        let work = DispatchWorkItem {
            do { try store.save(items) } catch { Log.error("store", "Could not save history: \(error.localizedDescription)") }
        }
        historySave = work
        io.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// On quit: everything pending is written now.
    func saveNow() {
        guard let store = workspaceStore else { return }
        workspaceSave?.cancel(); tabsSave?.cancel(); historySave?.cancel()
        let ws = workspace, file = TabsFile(tabs: tabs, selected: selectedId, groups: groups), items = history
        Log.info("app", "Quit: saving \(ws.collections.count) collections, \(ws.environments.count) environments, \(items.count) history items")
        io.sync {
            do { try store.save(ws) } catch { Log.error("store", "Could not save on quit: \(error.localizedDescription)") }
            try? TabStore.save(file)
            if historyLoaded { try? historyStore?.save(items) }
        }
    }
}
