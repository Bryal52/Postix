import PostixCore
import SwiftUI

/// Settings → Features: the security features (off until switched on) and every other function of Postix
/// (on until switched off).
struct FeaturesView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var flags = FeatureFlags.shared
    @AppStorage(Features.encryptFilesKey) private var encryptFiles = false
    @AppStorage(Features.passwordExportKey) private var passwordExport = false
    @AppStorage(Features.appLockKey) private var appLock = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Features").font(.system(size: 15, weight: .semibold))
                Text("BETA")
                    .font(.system(size: 9.5, weight: .bold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Brand.accent.opacity(0.14), in: Capsule())
                    .foregroundStyle(Brand.accent)
            }
            .padding(.bottom, 4)
            Text("Turn on the parts you want, turn off what you don't use. Nothing is ever lost: switching back brings it all back.")
                .font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)
            ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
            groupTitle("Security")
            VStack(spacing: 0) {
                row("Encrypt data files", "lock.doc",
                    "Collections, environments, globals, flows and open tabs are written encrypted (AES-256); the key stays in your Keychain. Off: they're written as plain JSON again.",
                    isOn: Binding(get: { encryptFiles }, set: { app.setEncryptFiles($0) }))
                Divider().padding(.leading, 44)
                row("Export with a password", "square.and.arrow.up.on.square",
                    "Adds \"Export with Password…\" to collections and environments: a .postix file nobody can open without the password. Opening such files always works.",
                    isOn: $passwordExport)
                Divider().padding(.leading, 44)
                row("Lock with \(AppLock.biometryName)", "touchid",
                    "Adds \"Lock Postix with \(AppLock.biometryName)\" to the Postix menu: the window stays empty until you unlock it, at start, after sleep and when the screen locks.",
                    isOn: Binding(get: { appLock }, set: { on in
                        appLock = on
                        if !on { UserDefaults.standard.set(false, forKey: AppLock.key); app.unlock() }
                    }))
            }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
            ForEach(Feature.Group.allCases, id: \.self) { g in
                groupTitle(g.rawValue)
                VStack(spacing: 0) {
                    let items = Feature.allCases.filter { $0.group == g }
                    ForEach(Array(items.enumerated()), id: \.element) { i, f in
                        if i > 0 { Divider().padding(.leading, 44) }
                        compactRow(f)
                    }
                }
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
            }
            }
            .padding(.bottom, 4)
            }
        }
        .padding(20)
        .frame(width: 540, height: 640)
        .tint(Brand.accent)
    }

    private func groupTitle(_ t: String) -> some View {
        Text(t.uppercased()).font(.system(size: 10.5, weight: .semibold)).tracking(0.4)
            .foregroundStyle(Palette.textTertiary)
            .padding(.leading, 4).padding(.top, 14).padding(.bottom, 6)
    }

    private func compactRow(_ f: Feature) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: f.icon).font(.system(size: 13)).foregroundStyle(flags.on(f) ? Brand.accent : Palette.textTertiary)
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.title).font(.system(size: 12.5, weight: .medium))
                Text(f.detail).font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: Binding(get: { flags.on(f) }, set: { flags.set(f, $0) }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
                .accessibilityIdentifier("feature." + f.rawValue)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func row(_ title: String, _ icon: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(Brand.accent)
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: isOn).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
        .padding(12)
    }
}
