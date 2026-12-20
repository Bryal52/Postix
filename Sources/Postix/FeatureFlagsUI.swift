import AppKit
import PostixCore
import SwiftUI

/// Redraws views when a switch in Settings → Features changes.
@MainActor
final class FeatureFlags: ObservableObject {
    static let shared = FeatureFlags()
    @Published private(set) var revision = 0
    private var observers: [NSObjectProtocol] = []

    private init() {
        observers.append(NotificationCenter.default.addObserver(forName: Feature.changed, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                self?.revision += 1
                if let f = n.object as? Feature { FeatureFlags.didChange(f) }
            }
        })
    }

    func on(_ f: Feature) -> Bool { _ = revision; return f.isOn }

    func set(_ f: Feature, _ on: Bool) { f.set(on) }

    /// Runtime side effects of switching off: stop what is running.
    static func didChange(_ f: Feature) {
        guard !f.isOn else { return }
        switch f {
        case .mockServer: MockServers.shared.stopAll()
        default: break
        }
    }
}

/// Shown where a switched-off feature would be (an open tab of it): the data is kept, the feature is off.
struct FeatureOffView: View {
    let feature: Feature
    @ObservedObject private var flags = FeatureFlags.shared

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: feature.icon).font(.system(size: 28, weight: .light)).foregroundStyle(Palette.textTertiary)
            Text("Turned off: \(feature.title)").font(.system(size: 14, weight: .semibold))
            Text("Switch it on in Settings → Features. Nothing was deleted.")
                .font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
            Button("Turn On") { flags.set(feature, true) }
                .buttonStyle(QuietButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
