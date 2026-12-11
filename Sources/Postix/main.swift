import PostixCore
import SwiftUI

/// The macOS 27 SDK turns `@State` into a macro whose plugin ships only with Xcode;
/// the property wrapper itself still works through an alias.
typealias UIState<Value> = SwiftUI.State<Value>

// Postix --render-preview out.png: draws the window with sample data (for checking the look), reads no user files.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--render-preview" {
    MainActor.assumeIsolated { Preview.render(to: CommandLine.arguments[2]) }
    exit(0)
}

// Postix --ui-check <dir>: types into fields and does what buttons do, off screen, with a fake server; saves screenshots.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--ui-check" {
    let code = MainActor.assumeIsolated { UICheck.run(CommandLine.arguments[2]) }
    exit(code)
}

// The real app writes ~/Library/Logs/Postix/postix.log (previews and checks don't).
Log.enableFile()
// Older versions wrote these with default permissions; tokens and secrets live here, so only the user may read them.
SecureFile.tighten(WorkspaceStore.defaultDirectory)
SecureFile.tighten(LogFile.defaultDirectory)

struct PostixApp: App {
    @StateObject private var model = AppModel()
    @AppStorage(Appearance.key) private var appearance = Appearance.system.rawValue

    init() { BracketWrap.install(); VariableHover.install() }

    var body: some Scene {
        Window("Postix", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 980, minHeight: 620)
                .onAppear { Appearance.apply(Appearance(rawValue: appearance) ?? .system) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.cancelAll(); model.saveNow()
                }
        }
        .defaultSize(width: 1280, height: 820)
        // No title bar band: the content runs to the top, the traffic lights sit over the rail.
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Collection") { model.newCollection() }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New Environment") { model.newEnvironment() }
                Divider()
                Button("Close Tab") { model.requestClose(model.selectedId) }
                .keyboardShortcut("w", modifiers: .command)
            }
            CommandGroup(after: .toolbar) {
                Picker("Appearance", selection: Binding(get: { appearance }, set: { v in
                    appearance = v
                    Appearance.apply(Appearance(rawValue: v) ?? .system)
                })) {
                    ForEach(Appearance.allCases) { a in Text(a.title).tag(a.rawValue) }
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
    }
}

PostixApp.main()
