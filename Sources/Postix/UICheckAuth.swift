import AppKit
import PostixCore
import SwiftUI

extension UICheck {
    /// JWT Bearer and NTLM forms: what's typed reaches the request, Send signs the token; light and dark pictures.
    static func authChecks(shot: (String) -> String) {
        let seen = SeenRequests()
        let api = MockTransport { r in seen.add(r); return HTTPResponse(status: 200, headers: [Header("Content-Type", "application/json")], body: Data(#"{"ok":true}"#.utf8), durationMs: 21) }
        var env = RequestEnvironment(name: "Dev", values: [EnvVariable("jwtSecret", "dev-secret", type: .secret), EnvVariable("userId", "u-7")])
        env.id = UUID()
        var ws = Workspace()
        ws.environments = [env]; ws.activeEnvironmentId = env.id

        // JWT
        var t = RequestTab()
        t.spec.url = "https://api.test/v1/me"
        t.spec.auth.type = .jwt; t.spec.auth.jwtSecret = "{{jwtSecret}}"
        t.spec.auth.jwtPayload = "{\n  \"sub\": \"{{userId}}\",\n  \"role\": \"tester\"\n}"; t.spec.auth.jwtHeader = #"{"kid":"key-1"}"#
        t.editor = .auth
        for dark in [false, true] {
            let app = AppModel(preview: ws, tabs: [t], transport: api)
            let w = Win(ContentView(), model: app, dark: dark)
            spin(0.4)
            if !dark {
                expect(w.field(value: "{{jwtSecret}}") != nil, "jwt ui: the secret field shows the request's value")
                expect(w.field(value: "Bearer") != nil, "jwt ui: header prefix field")
                app.send(app.selectedId)
                spin(3) { app.executions[app.selectedId]?.response != nil }
                let header = seen.last?.value(forHTTPHeaderField: "Authorization") ?? ""
                let token = header.replacingOccurrences(of: "Bearer ", with: "")
                let payload = token.split(separator: ".").dropFirst().first.flatMap { JWT.base64Any(String($0)) }
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                expect(header.hasPrefix("Bearer ") && token.split(separator: ".").count == 3 && payload?["sub"] as? String == "u-7" && payload?["iat"] != nil,
                       "jwt ui: Send signs the token with the environment's values: \(payload ?? [:])")
                spin(0.3)
            }
            w.snapshot(shot("51-jwt-\(dark ? "dark" : "light")"))
        }
        // RS256: the private key box instead of the secret
        var rs = t; rs.id = UUID(); rs.spec.auth.jwtAlgorithm = .rs256; rs.spec.auth.jwtPrivateKey = ""
        let rsApp = AppModel(preview: ws, tabs: [rs], transport: api)
        let rw = Win(ContentView(), model: rsApp, dark: true)
        spin(0.4)
        expect(rw.field(value: "{{jwtSecret}}") == nil, "jwt ui: RS256 asks for a private key, not a secret")
        rw.snapshot(shot("51-jwt-rs256-dark"))

        // NTLM
        var n = RequestTab()
        n.spec.url = "https://intranet.corp.test/api/reports"
        n.spec.auth.type = .ntlm; n.spec.auth.username = "alice"; n.spec.auth.password = "{{ntlmPassword}}"; n.spec.auth.ntlmDomain = "CORP"
        n.editor = .auth
        for dark in [false, true] {
            let app = AppModel(preview: ws, tabs: [n], transport: api)
            let w = Win(ContentView(), model: app, dark: dark)
            spin(0.4)
            if !dark {
                expect(w.field(value: "CORP") != nil && w.field(value: "alice") != nil && w.field(placeholder: "optional") != nil,
                       "ntlm ui: username, domain and workstation fields")
                w.type("WS-01", into: w.field(placeholder: "optional"))
                spin(0.2)
                expect(app.tab(app.selectedId)?.spec.auth.ntlmWorkstation == "WS-01", "ntlm ui: typing reaches the request")
            }
            w.snapshot(shot("52-ntlm-\(dark ? "dark" : "light")"))
        }
    }
}

/// Requests a mock transport saw (ui-check).
final class SeenRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [URLRequest] = []
    func add(_ r: URLRequest) { lock.withLock { list.append(r) } }
    var last: URLRequest? { lock.withLock { list.last } }
    var all: [URLRequest] { lock.withLock { list } }
    func reset() { lock.withLock { list = [] } }
}
