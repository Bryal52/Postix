import AppKit
import CryptoKit
import PostixCore
import SwiftUI

extension UICheck {
    /// Online / Offline: Offline by default; the pill and its three choices; a held-back request shows the offline
    /// panel and the hint at the pill; switching to Online sends it and is remembered (encrypted) for the next launch.
    static func networkModeChecks(shot: (String) -> String) {
        let keepController = NetworkModeController.shared, keepProbe = NetworkMode.probe, keepOnline = NetworkMode.isOnline
        defer { NetworkModeController.shared = keepController; NetworkMode.probe = keepProbe; NetworkMode.isOnline = keepOnline }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-ui-netmode-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = SymmetricKey(size: .bits256)
        let file = dir.appendingPathComponent("settings.bin")
        let mode = NetworkModeController(store: AppSettingsStore(file: file, key: { key }))
        NetworkModeController.shared = mode
        expect(!mode.online && !NetworkMode.isOnline, "network mode: Offline by default")

        // A transport that obeys Offline like the real one but answers itself (nothing leaves the Mac in this check)
        struct Gate: HTTPTransport {
            func send(_ r: URLRequest, options: TransportOptions) async throws -> HTTPResponse {
                if let u = r.url, let why = NetworkMode.blockReason(for: u) { NetworkMode.blocked(); throw TransportError.failed(why) }
                return HTTPResponse(status: 200, headers: [Header("Content-Type", "application/json")], body: Data(#"{"paid":true}"#.utf8), durationMs: 12)
            }
        }
        var tab = RequestTab()
        tab.spec = (try? RequestSpec(curl: "curl https://api.bank.test/v1/pay")) ?? RequestSpec()
        let app = AppModel(preview: Workspace(), tabs: [tab], transport: Gate())
        app.send(tab.id)
        spin(3) { app.executions[tab.id] != nil && !app.runningTabs.contains(tab.id) }
        let err = app.executions[tab.id]?.error
        expect(NetworkMode.isOfflineBlock(err) && err?.contains("api.bank.test") == true, "network mode: the request is held back with a reason: \(err ?? "nil")")
        spin(0.5) { mode.hintShown }
        expect(mode.hintShown, "network mode: the hint at the switch shows")
        for dark in [false, true] {
            let w = Win(ContentView(), model: app, dark: dark)
            spin(0.8)
            w.snapshot(shot("54-offline-\(dark ? "dark" : "light")"))
        }

        // The popover: three choices and both captions
        NetworkMode.probe = { true }
        mode.runCheck()
        spin(2) { mode.check == .available }
        expect(mode.check == .available, "network mode: check → network available")
        for dark in [false, true] {
            Win(NetworkModePopover(mode: mode), model: app, size: NSSize(width: 330, height: 200), dark: dark).snapshot(shot("55-network-popover-ok-\(dark ? "dark" : "light")"))
        }
        NetworkMode.probe = { false }
        mode.runCheck()
        spin(2) { mode.check == .unavailable }
        expect(mode.check == .unavailable, "network mode: check → no network")
        Win(NetworkModePopover(mode: mode), model: app, size: NSSize(width: 330, height: 200), dark: false).snapshot(shot("55-network-popover-none-light"))

        // Switch to Online (the panel's button): sends, hides the hint, remembered encrypted
        NetworkMode.probe = { true }
        mode.setOnline(true)
        app.send(tab.id)
        spin(3) { app.executions[tab.id]?.response != nil }
        expect(app.executions[tab.id]?.response?.status == 200 && !mode.hintShown, "network mode: Online sends it, the hint goes away")
        let bytes = (try? Data(contentsOf: file)) ?? Data()
        expect(SealedFile.isSealed(bytes) && !String(decoding: bytes, as: UTF8.self).lowercased().contains("online"), "network mode: the choice is saved encrypted")
        let restarted = NetworkModeController(store: AppSettingsStore(file: file, key: { key }))
        expect(restarted.online && NetworkMode.isOnline, "network mode: the next launch starts Online")
        NetworkModeController.shared = restarted
        let w = Win(ContentView(), model: app, dark: false)
        spin(0.6)
        w.snapshot(shot("56-online-light"))
        restarted.setOnline(false)
        expect(!NetworkModeController(store: AppSettingsStore(file: file, key: { key })).online, "network mode: back to Offline is remembered too")
    }
}
