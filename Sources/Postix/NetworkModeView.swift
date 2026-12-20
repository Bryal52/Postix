import PostixCore
import SwiftUI

/// Online / Offline for the whole app. Offline until the user picks Online; the choice is kept in the
/// encrypted settings file (AppSettingsStore), never in UserDefaults.
@MainActor
final class NetworkModeController: ObservableObject {
    enum Check: Equatable { case none, checking, available, unavailable }

    /// The real app sets one that reads and writes the settings file (see main.swift); checks and previews
    /// use one without a file, so nothing touches the Keychain.
    static var shared = NetworkModeController(store: nil)

    @Published private(set) var online: Bool
    @Published var check: Check = .none
    @Published var popoverShown = false
    /// The pulsing ring and "Switch to Online here" bubble after something was held back by Offline.
    @Published var hintShown = false
    let store: AppSettingsStore?
    private var hintTask: Task<Void, Never>?

    init(store: AppSettingsStore?) {
        self.store = store
        if let store {
            let saved = store.load()
            online = saved.online
            NetworkMode.isOnline = saved.online
            if let p = store.problem { Log.info("network", p) }
            Log.info("network", "Started \(saved.online ? "Online" : "Offline")")
        } else {
            // No settings file (previews, checks): show the mode as it is, don't change it.
            online = NetworkMode.isOnline
        }
        NetworkMode.onBlocked = { Task { @MainActor in NetworkModeController.shared.showHint() } }
    }

    func setOnline(_ on: Bool) {
        NetworkMode.isOnline = on
        online = on
        store?.save(.init(online: on))
        Log.info("network", on ? "Switched to Online" : "Switched to Offline")
        if on { hideHint(); runCheck() }
    }

    func runCheck() {
        guard check != .checking else { return }
        check = .checking
        Task {
            let ok = await NetworkMode.checkNetwork()
            check = ok ? .available : .unavailable
        }
    }

    func showHint() {
        guard !online else { return }
        hintShown = true
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if !Task.isCancelled { self?.hintShown = false }
        }
    }

    func hideHint() { hintTask?.cancel(); hintShown = false }
}

/// The pill above the environment picker: a dot and "Online"/"Offline"; a click opens the three choices.
struct NetworkModePill: View {
    @ObservedObject var mode = NetworkModeController.shared
    @State private var pulse = false
    @State private var hover = false

    var body: some View {
        Button {
            mode.hideHint()
            mode.popoverShown.toggle()
        } label: {
            HStack(spacing: 5) {
                Circle().fill(mode.online ? Brand.green : Brand.amber).frame(width: 7, height: 7)
                Text(mode.online ? "Online" : "Offline").font(.system(size: 11, weight: .semibold))
                Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold)).foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, 9)
            .frame(height: 20)
            .background(Capsule().fill(hover || mode.popoverShown ? Palette.hover : Palette.page.opacity(0.7)))
            .overlay(Capsule().strokeBorder(mode.hintShown ? Brand.accent.opacity(0.7) : Palette.border, lineWidth: 1))
            .background {
                if mode.hintShown {
                    ForEach(0..<2) { i in
                        Capsule().stroke(Brand.accent, lineWidth: 2)
                            .scaleEffect(pulse ? 1.45 : 1)
                            .opacity(pulse ? 0 : 0.7)
                            .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false).delay(Double(i) * 0.8), value: pulse)
                    }
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.text)
        .onHover { hover = $0 }
        .focusable(false)
        .focusEffectDisabled()
        .help(mode.online ? "Online: requests go anywhere. Click to change." : "Offline: only this Mac and the local network are reached. Click to change.")
        .accessibilityLabel(mode.online ? "Online" : "Offline")
        .popover(isPresented: $mode.popoverShown, arrowEdge: .bottom) { NetworkModePopover(mode: mode) }
        .onChange(of: mode.hintShown) { pulse = false; if mode.hintShown { DispatchQueue.main.async { pulse = true } } }
        .onAppear { if mode.hintShown { DispatchQueue.main.async { pulse = true } } }
    }
}

/// Online, Offline, Check network — and what the check found.
struct NetworkModePopover: View {
    @ObservedObject var mode: NetworkModeController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Network").font(.system(size: 13, weight: .semibold))
            HStack(spacing: 6) {
                choice("Online", icon: "globe", selected: mode.online) { mode.setOnline(true) }
                choice("Offline", icon: "wifi.slash", selected: !mode.online) { mode.setOnline(false) }
                choice("Check network", icon: "arrow.triangle.2.circlepath", selected: false) { mode.runCheck() }
            }
            Text(mode.online ? "Requests go to any server." : "Only this Mac and the local network (localhost, 192.168.x.x, …) are reached.")
                .font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            status
        }
        .padding(14)
        .frame(width: 330)
        .background(Palette.surface)
    }

    @ViewBuilder private var status: some View {
        switch mode.check {
        case .none: EmptyView()
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking the network…").font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary)
            }
        case .available, .unavailable:
            let ok = mode.check == .available
            Button { mode.runCheck() } label: {
                HStack(spacing: 6) {
                    Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    Text(ok ? "Network is available — you can work online and offline." : "No network — you can only work offline.")
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(ok ? Brand.green : Brand.amber)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7).fill((ok ? Brand.green : Brand.amber).opacity(0.1)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click to check again")
        }
    }

    private func choice(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 14))
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundStyle(selected ? Brand.accent : Palette.text)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Brand.accent.opacity(0.12) : Palette.surfaceAlt))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Brand.accent.opacity(0.6) : Palette.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// The bubble under the pill: "Switch to Online here".
struct NetworkModeHint: View {
    @ObservedObject var mode = NetworkModeController.shared

    var body: some View {
        if mode.hintShown && !mode.popoverShown {
            VStack(alignment: .leading, spacing: 3) {
                Text("You're offline").font(.system(size: 12, weight: .semibold))
                Text("Switch to Online here to reach outside servers.")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(width: 210, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Brand.accent.opacity(0.7), lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                // A small pointer up to the pill
                Rectangle().fill(Palette.surface)
                    .frame(width: 10, height: 10)
                    .overlay(alignment: .topLeading) {
                        Path { p in p.move(to: CGPoint(x: 0, y: 10)); p.addLine(to: .zero); p.addLine(to: CGPoint(x: 10, y: 0)) }
                            .stroke(Brand.accent.opacity(0.7), lineWidth: 1)
                    }
                    .rotationEffect(.degrees(45))
                    .offset(x: -20, y: -5)
            }
            .compositingGroup()
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .onTapGesture { mode.hideHint(); mode.popoverShown = true }
            .transition(.opacity)
            .accessibilityLabel("You're offline. Switch to Online here.")
        }
    }
}

/// In the response area when the request was held back by Offline: not an error, a choice.
struct OfflinePanel: View {
    let reason: String
    var onSwitch: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.slash").font(.system(size: 28, weight: .light)).foregroundStyle(Brand.amber)
            Text("You're offline").font(.system(size: 15, weight: .semibold))
            Text(reason)
                .font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onSwitch) {
                Label("Switch to Online and send", systemImage: "globe")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .padding(.top, 4)
            Text("Or keep working offline — requests to this Mac and your local network still go.")
                .font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
