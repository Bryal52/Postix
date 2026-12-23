import PostixCore
import SwiftUI

/// The macOS 27 SDK turns `@State` into a macro whose plugin ships only with Xcode;
/// the property wrapper itself still works through an alias.
typealias UIState<Value> = SwiftUI.State<Value>

// Postix --render-preview out.png: draws the window with sample data (for checking the look), reads no user files.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--render-preview" {
    MainActor.assumeIsolated { QuietWindows.start(); Preview.render(to: CommandLine.arguments[2]) }
    exit(0)
}

// Postix --ui-check <dir>: types into fields and does what buttons do, off screen, with a fake server; saves screenshots.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--ui-check" {
    let code = MainActor.assumeIsolated { QuietWindows.start(); return UICheck.run(CommandLine.arguments[2]) }
    exit(code)
}

// The real app writes ~/Library/Logs/Postix/postix.log (previews and checks don't).
Log.enableFile()
// Older versions wrote these with default permissions; tokens and secrets live here, so only the user may read them.
SecureFile.tighten(WorkspaceStore.defaultDirectory)
SecureFile.tighten(LogFile.defaultDirectory)
// Online/Offline: Offline until the user picks Online; the choice is kept encrypted in the data folder.
MainActor.assumeIsolated { NetworkModeController.shared = NetworkModeController(store: .app) }

struct PostixApp: App {
    @StateObject private var model = AppModel()
    @AppStorage(Appearance.key) private var appearance = Appearance.system.rawValue
    @AppStorage(Features.appLockKey) private var appLockFeature = false
    @AppStorage(Feature.grpc.key) private var grpcFeature = true
    @AppStorage(Feature.search.key) private var searchFeature = true
    @AppStorage(Feature.certificatesProxy.key) private var certsFeature = true

    init() { BracketWrap.install(); VariableHover.install(); SetAsVariableMenu.install() }

    var body: some Scene {
        Window("Postix", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 980, minHeight: 620)
                .onAppear { Appearance.apply(Appearance(rawValue: appearance) ?? .system) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.cancelAll(); model.saveNow()
                }
                // postix://curl?c=… from Snifix "Open in Postix": a new tab, not sent
                .onOpenURL { model.open(url: $0) }
        }
        .handlesExternalEvents(matching: ["*"])
        .defaultSize(width: 1280, height: 820)
        // No title bar band: the content runs to the top, the traffic lights sit over the rail.
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Collection") { model.newCollection() }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New Environment") { model.newEnvironment() }
                Button("New HTTP Request") { model.addTab() }
                    .keyboardShortcut("t", modifiers: .command)
                if grpcFeature {
                    Button("New gRPC Request") { model.newGrpcTab() }
                        .keyboardShortcut("g", modifiers: [.command, .shift])
                }
                Divider()
                Button("Close Tab") { model.requestClose(model.selectedId) }
                .keyboardShortcut("w", modifiers: .command)
                if searchFeature {
                    Divider()
                    Button("Search Everything…") { model.searchOpen.toggle() }
                    .keyboardShortcut("k", modifiers: .command)
                }
            }
            CommandGroup(after: .toolbar) {
                Picker("Appearance", selection: Binding(get: { appearance }, set: { v in
                    appearance = v
                    Appearance.apply(Appearance(rawValue: v) ?? .system)
                })) {
                    ForEach(Appearance.allCases) { a in Text(a.title).tag(a.rawValue) }
                }
            }
            CommandGroup(after: .appSettings) {
                if appLockFeature {
                    Toggle("Lock Postix with \(AppLock.biometryName)", isOn: Binding(get: { AppLock.enabled }, set: { AppLock.setEnabled($0, app: model) }))
                    Button("Lock Now") { model.lock() }
                        .keyboardShortcut("l", modifiers: [.command, .control])
                        .disabled(!AppLock.enabled)
                }
            }
            CommandGroup(after: .help) {
                Button("Show Log File in Finder") {
                    if let f = Log.file {
                        f.flush()
                        NSWorkspace.shared.activateFileViewerSelecting([f.current])
                    }
                }
            }
        }
        Settings {
            TabView {
                FeaturesView()
                    .environmentObject(model)
                    .tabItem { Label("Features", systemImage: "switch.2") }
                if certsFeature {
                    NetworkSettingsView()
                        .tabItem { Label("Certificates & Proxy", systemImage: "network.badge.shield.half.filled") }
                }
            }
        }
    }
}

PostixApp.main()
