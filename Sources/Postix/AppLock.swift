import AppKit
import LocalAuthentication
import PostixCore
import SwiftUI

/// "Lock Postix": when on, the window shows nothing until Touch ID or the Mac's password — at launch,
/// after sleep, when the screen locks, and on "Lock Now".
@MainActor
enum AppLock {
    static let key = "appLock"
    static var enabled: Bool { Features.appLock && UserDefaults.standard.bool(forKey: key) }

    /// Touch ID (or the Mac's password when there's no Touch ID). Replaced in the UI check.
    static var authenticate: (_ reason: String, _ done: @escaping @MainActor (Bool, String?) -> Void) -> Void = { reason, done in
        let ctx = LAContext()
        ctx.localizedFallbackTitle = "Use Password…"
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            done(false, err?.localizedDescription ?? "This Mac can't check who you are")
            return
        }
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, e in
            let message = (e as? LAError).flatMap { $0.code == .userCancel || $0.code == .appCancel || $0.code == .systemCancel ? nil : $0.localizedDescription }
            DispatchQueue.main.async { done(ok, message) }
        }
    }

    static var biometryName: String {
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return ctx.biometryType == .touchID ? "Touch ID" : "your Mac password"
    }

    /// Turning the lock on asks first, so it can't lock someone out who can't pass the check.
    static func setEnabled(_ on: Bool, app: AppModel) {
        guard on else {
            authenticate("turn off the lock") { ok, _ in
                if ok { UserDefaults.standard.set(false, forKey: key); Log.info("app", "App lock turned off") }
                app.objectWillChange.send()
            }
            return
        }
        authenticate("lock Postix with \(biometryName)") { ok, message in
            if ok { UserDefaults.standard.set(true, forKey: key); Log.info("app", "App lock turned on") }
            else if let message { app.lockMessage = message }
            app.objectWillChange.send()
        }
    }

    /// Locks on sleep and on screen lock.
    static func watch(_ app: AppModel) {
        let lock: @Sendable (Notification) -> Void = { [weak app] _ in
            Task { @MainActor in if enabled { app?.lock() } }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: lock)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: lock)
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: lock)
    }
}

/// What the window shows while Postix is locked: no data at all.
struct LockScreen: View {
    @EnvironmentObject var app: AppModel
    @State private var asking = false

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(Brand.accent)
            Text("Postix is locked").font(.system(size: 18, weight: .semibold))
            Text("Your collections, environments and history are encrypted on this Mac.")
                .font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary)
            Button { unlock() } label: {
                Label("Unlock with \(AppLock.biometryName)", systemImage: "touchid").padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(asking)
            if let m = app.lockMessage {
                Text(m).font(.system(size: 12)).foregroundStyle(Brand.red)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.page)
        .onAppear { if !app.isPreview { unlock() } }
    }

    private func unlock() {
        guard !asking else { return }
        asking = true
        AppLock.authenticate("unlock Postix") { ok, message in
            asking = false
            if ok { app.unlock() } else { app.lockMessage = message }
        }
    }
}
