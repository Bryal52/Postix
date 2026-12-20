import AppKit
import UniformTypeIdentifiers
import PostixCore
import SwiftUI

/// Settings → Certificates & Proxy: client certificates (mTLS) per host and the proxy every request uses.
/// Hosts, file paths and the proxy address go to network.json; passwords go to the Keychain.
final class NetworkSettingsModel: ObservableObject {
    let config: NetworkConfig
    @Published var settings: NetworkSettings { didSet { if settings != oldValue { config.settings = settings } } }
    @Published var passphrases: [UUID: String]
    @Published var proxyPassword: String { didSet { if proxyPassword != oldValue { config.proxyPassword = proxyPassword } } }

    init(config: NetworkConfig = .shared) {
        self.config = config
        let s = config.settings
        settings = s
        passphrases = Dictionary(uniqueKeysWithValues: s.certificates.map { ($0.id, config.passphrase(for: $0.id)) })
        proxyPassword = s.proxy.mode == .custom && !s.proxy.username.isEmpty ? config.proxyPassword : ""
    }

    func setPassphrase(_ value: String, for id: UUID) {
        passphrases[id] = value
        config.setPassphrase(value, for: id)
        objectWillChange.send()
    }

    func addCertificate() {
        settings.certificates.append(ClientCertificate())
    }

    func remove(_ id: UUID) {
        config.removeCertificate(id)
        passphrases[id] = nil
        settings = config.settings
    }

    /// "Ready: postix-client" or what's wrong, for the row's status line. Nil until host and file are filled in.
    func status(of cert: ClientCertificate) -> (ok: Bool, text: String)? {
        guard !cert.path.isEmpty else { return nil }
        let host = cert.pattern.host.isEmpty ? "this host" : cert.pattern.host
        switch NetworkConfig.loadIdentity(path: (cert.path as NSString).expandingTildeInPath,
                                          passphrase: passphrases[cert.id] ?? "", host: host) {
        case .success(let identity):
            var c: SecCertificate?
            SecIdentityCopyCertificate(identity, &c)
            let name = c.flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? "certificate"
            return (true, "Ready: \(name)")
        case .failure(let e):
            return (false, e.localizedDescription.replacingOccurrences(of: " Fix it in Settings → Certificates & Proxy.", with: "")
                .replacingOccurrences(of: " Check the path in Settings → Certificates & Proxy.", with: ""))
        }
    }
}

struct NetworkSettingsView: View {
    @StateObject private var model: NetworkSettingsModel

    init(model: NetworkSettingsModel = NetworkSettingsModel()) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Certificates & Proxy").font(.system(size: 15, weight: .semibold)).padding(.bottom, 4)
                Text("Used by every request: Send, Runner, Flows, OAuth tokens and pm.sendRequest. Passwords are kept in your Keychain.")
                    .font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 16)

                sectionTitle("Client certificates", "person.badge.key")
                Text("For servers that want mutual TLS (mTLS). Postix sends the certificate only to its host; wildcards like *.bank.test work.")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 8)
                VStack(spacing: 0) {
                    if model.settings.certificates.isEmpty {
                        Text("No certificates yet.")
                            .font(.system(size: 12)).foregroundStyle(Palette.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                    ForEach($model.settings.certificates) { $cert in
                        if cert.id != model.settings.certificates.first?.id { Divider() }
                        CertificateRow(cert: $cert, model: model)
                    }
                }
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
                AddRowButton(title: "Add Certificate") { model.addCertificate() }
                    .padding(.top, 8)
                    .accessibilityIdentifier("network.addCertificate")

                sectionTitle("Proxy", "network").padding(.top, 22)
                proxySection
            }
            .padding(20)
        }
        .frame(width: 560, height: 560)
        .tint(Brand.accent)
    }

    private func sectionTitle(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 12.5)).foregroundStyle(Brand.accent)
            Text(title).font(.system(size: 13, weight: .semibold))
        }
        .padding(.bottom, 4)
    }

    private var proxySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("", selection: $model.settings.proxy.mode) {
                ForEach(ProxyMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 340)
            .padding(.bottom, 8)
            .accessibilityIdentifier("network.proxyMode")

            Text(modeNote)
                .font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, model.settings.proxy.mode == .custom ? 10 : 0)

            if model.settings.proxy.mode == .custom {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        field("Host", "proxy.corp.test", text: $model.settings.proxy.host)
                            .accessibilityIdentifier("network.proxyHost")
                        VStack(alignment: .leading, spacing: 4) {
                            label("Port")
                            TextField("8080", value: $model.settings.proxy.port, format: .number.grouping(.never))
                                .textFieldStyle(.roundedBorder).frame(width: 80)
                        }
                    }
                    HStack(spacing: 16) {
                        Toggle("HTTP", isOn: $model.settings.proxy.forHTTP)
                        Toggle("HTTPS", isOn: $model.settings.proxy.forHTTPS)
                    }
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    HStack(spacing: 8) {
                        field("Username", "optional", text: $model.settings.proxy.username)
                        VStack(alignment: .leading, spacing: 4) {
                            label("Password")
                            SecureField("optional", text: $model.proxyPassword).textFieldStyle(.roundedBorder)
                        }
                    }
                    field("Don't use the proxy for", "intranet.test, *.corp.test", text: $model.settings.proxy.bypass)
                    Text("localhost and 127.0.0.1 always skip the proxy.")
                        .font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
                }
                .padding(12)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
            }
        }
    }

    private var modeNote: String {
        switch model.settings.proxy.mode {
        case .system: return "Uses the proxy from macOS System Settings → Network, if one is set."
        case .none: return "Connects straight to every server, even if macOS has a proxy set."
        case .custom: return "Every request goes through this proxy, except the hosts listed below."
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textSecondary)
    }

    private func field(_ title: String, _ prompt: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label(title)
            TextField(prompt, text: text).textFieldStyle(.roundedBorder)
        }
    }
}

private struct CertificateRow: View {
    @Binding var cert: ClientCertificate
    @ObservedObject var model: NetworkSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Toggle("", isOn: $cert.enabled).toggleStyle(.switch).labelsHidden().controlSize(.small)
                    .help(cert.enabled ? "Used for this host" : "Not used")
                TextField("api.bank.test or *.bank.test:8443", text: $cert.host)
                    .textFieldStyle(.roundedBorder)
                Button { model.remove(cert.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Palette.textSecondary)
                    .help("Remove this certificate and its password")
            }
            HStack(spacing: 8) {
                Image(systemName: "doc.badge.gearshape").foregroundStyle(Palette.textSecondary).frame(width: 30)
                Text(cert.path.isEmpty ? "No file chosen" : (cert.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 12))
                    .foregroundStyle(cert.path.isEmpty ? Palette.textTertiary : Palette.text)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(cert.path)
                Button("Choose…") { choose() }.controlSize(.small)
            }
            HStack(spacing: 8) {
                Color.clear.frame(width: 30, height: 1)
                SecureField("File password", text: Binding(get: { model.passphrases[cert.id] ?? "" },
                                                           set: { model.setPassphrase($0, for: cert.id) }))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                if let s = model.status(of: cert) {
                    Label(s.text, systemImage: s.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(s.ok ? Brand.green : Brand.red)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .opacity(cert.enabled ? 1 : 0.6)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pkcs12]
        panel.allowsOtherFileTypes = true
        panel.message = "Choose a client certificate (.p12 or .pfx)"
        if panel.runModal() == .OK, let url = panel.url { cert.path = url.path }
    }
}
