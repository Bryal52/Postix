import PostixCore
import SwiftUI

/// JWT Bearer: algorithm, secret or private key, payload and header JSON, where the token goes.
struct JWTFields: View {
    @Binding var auth: RequestAuth
    @EnvironmentObject var app: AppModel
    @State private var preview: (text: String, ok: Bool)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Algorithm").frame(width: 96, alignment: .leading)
                Picker("", selection: $auth.jwtAlgorithm) {
                    ForEach(JWTAlgorithm.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().frame(width: 110)
            }
            if auth.jwtAlgorithm.usesSecret {
                AuthField(title: "Secret", value: $auth.jwtSecret, prompt: "{{jwtSecret}}")
                HStack {
                    Spacer().frame(width: 96)
                    Toggle("Secret is Base64 encoded", isOn: $auth.jwtSecretBase64).toggleStyle(.checkbox)
                }
            } else {
                block("Private Key", $auth.jwtPrivateKey, height: 92,
                      placeholder: auth.jwtAlgorithm.rawValue.hasPrefix("ES") ? "-----BEGIN EC PRIVATE KEY-----  or  -----BEGIN PRIVATE KEY-----"
                                                                             : "-----BEGIN RSA PRIVATE KEY-----  or  -----BEGIN PRIVATE KEY-----")
            }
            block("Payload", $auth.jwtPayload, height: 84, placeholder: #"{ "sub": "{{userId}}" }"#, json: true)
            block("Header", $auth.jwtHeader, height: 44, placeholder: #"{ "kid": "key-1" }"#, json: true)
            HStack(spacing: 14) {
                Text("Add Token To").frame(width: 96, alignment: .leading)
                Picker("", selection: $auth.jwtInHeader) {
                    Text("Request Header").tag(true)
                    Text("Query Param").tag(false)
                }
                .labelsHidden().frame(width: 150)
                if auth.jwtInHeader {
                    Text("Prefix").foregroundStyle(Palette.textSecondary)
                    TextField("Bearer", text: $auth.jwtHeaderPrefix).textFieldStyle(.roundedBorder).frame(width: 90)
                } else {
                    Text("Name").foregroundStyle(Palette.textSecondary)
                    TextField("token", text: $auth.jwtQueryKey).textFieldStyle(.roundedBorder).frame(width: 110)
                }
            }
            .font(.system(size: 12))
            HStack(spacing: 12) {
                Spacer().frame(width: 96)
                Toggle("Add \"iat\" (issued now) when the payload has none", isOn: $auth.jwtAddIat).toggleStyle(.checkbox)
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Spacer().frame(width: 96)
                Button("Preview Token") { makePreview() }
                if let p = preview {
                    Text(p.text)
                        .font(.system(size: 11, design: p.ok ? .monospaced : .default))
                        .foregroundStyle(p.ok ? Palette.textSecondary : Brand.red)
                        .lineLimit(2).truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            Text("Signed on Send, after {{variables}} are filled. Keys and secrets stay in this request; keep them in Secret variables.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: auth) { preview = nil }
    }

    private func block(_ title: String, _ text: Binding<String>, height: CGFloat, placeholder: String, json: Bool = false) -> some View {
        HStack(alignment: .top) {
            Text(title).frame(width: 96, alignment: .leading).padding(.top, 4)
            CodeEditor(text: text, placeholder: placeholder, language: json ? .json : .plain)
                .frame(height: height)
        }
    }

    private func makePreview() {
        do {
            let store = app.variableStore(for: app.tab(app.selectedId))
            let t = try JWT.token(for: auth, fill: { store.replaceIn($0) })
            preview = (t, true)
        } catch {
            preview = (error.localizedDescription, false)
        }
    }
}

/// NTLM: user, password, domain, workstation; the handshake runs on Send.
struct NTLMFields: View {
    @Binding var auth: RequestAuth

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AuthField(title: "Username", value: $auth.username, prompt: "{{user}}")
            AuthField(title: "Password", value: $auth.password, prompt: "{{password}}")
            AuthField(title: "Domain", value: $auth.ntlmDomain, prompt: "CORP (optional)")
            AuthField(title: "Workstation", value: $auth.ntlmWorkstation, prompt: "optional")
            Text("NTLMv2. Postix answers the server's NTLM challenge on the same connection, as Windows servers (IIS) expect.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct AuthField: View {
    let title: String
    @Binding var value: String
    var prompt = ""

    var body: some View {
        HStack {
            Text(title).frame(width: 96, alignment: .leading)
            TextField(title, text: $value, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
        }
    }
}
