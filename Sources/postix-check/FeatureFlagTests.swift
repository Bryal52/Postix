import Foundation
import PostixCore

extension Tests {
    /// Settings → Features switches: all on by default, kept, and a switched-off feature does no work.
    static func featureFlagTests() {
        let suite = "postix-flags-\(UUID().uuidString)"
        let saved = Feature.store
        guard let d = UserDefaults(suiteName: suite) else { check(false, "flags: test defaults"); return }
        Feature.store = d
        defer { Feature.store = saved; d.removePersistentDomain(forName: suite) }

        check(Feature.allCases.allSatisfy(\.isOn), "flags: every feature is on by default")
        check(Set(Feature.allCases.map(\.rawValue)).count == Feature.allCases.count && Feature.allCases.count == 22, "flags: 22 unique ids")
        check(Feature.Group.allCases.allSatisfy { g in Feature.allCases.contains { $0.group == g } }, "flags: every group has features")
        Feature.grpc.set(false)
        check(!Feature.grpc.isOn && d.object(forKey: "feature.grpc") as? Bool == false, "flags: a switch is kept")
        Feature.grpc.set(true)
        check(Feature.grpc.isOn, "flags: switched back on")

        let api = MockTransport { _ in
            HTTPResponse(status: 200, headers: [Header("Set-Cookie", "sid=abc; Path=/")], body: Data(#"{"ok":true}"#.utf8), durationMs: 1)
        }
        func run(_ spec: RequestSpec, scripts: [Scripts] = [], jar: CookieJar? = nil, data: RunDataRow? = nil) -> Execution {
            let r = RequestRunner(store: VariableStore(), transport: api)
            r.cookieJar = jar
            return wait { await r.run(.init(spec: spec, scripts: scripts, context: .init(iterationData: data))) }
        }
        var spec = RequestSpec()
        spec.url = "https://api.test/x"

        // Scripts off: kept but not run
        let script = Scripts(pre: "pm.variables.set('ran', 'yes')", post: "pm.test('t', () => {}); pm.visualizer.set('<b>{{ok}}</b>', pm.response.json())")
        var ex = run(spec, scripts: [script])
        check(ex.tests.count == 1 && ex.visualization != nil, "flags: scripts and visualizer run while on")
        Feature.visualizer.set(false)
        ex = run(spec, scripts: [script])
        check(ex.tests.count == 1 && ex.visualization == nil, "flags: visualizer off → no page")
        Feature.visualizer.set(true)
        Feature.scripts.set(false)
        ex = run(spec, scripts: [script])
        check(ex.tests.isEmpty && ex.locals["ran"] == nil && ex.response?.status == 200, "flags: scripts off → not run, request still sent")
        Feature.scripts.set(true)

        // Auth type off: refused with a note, never sent without auth
        var jwt = spec
        jwt.auth.type = .jwt; jwt.auth.jwtSecret = "s"
        Feature.authJWT.set(false)
        ex = run(jwt)
        check(ex.response == nil && ex.error?.contains("JWT Bearer") == true && ex.error?.contains("turned off in Settings → Features") == true,
              "flags: auth type off → refused: \(ex.error ?? "")")
        check(Feature.authRefusal(.bearer) == nil && Feature.authRefusal(.jwt) != nil, "flags: only switchable auth types are refused")
        Feature.authJWT.set(true)
        check(run(jwt).response?.status == 200, "flags: auth type on again → sent")

        // Cookie jar off: nothing written
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-flags-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cookies.json")
        Feature.cookieJar.set(false)
        _ = run(spec, jar: CookieJar(file: file))
        check(!FileManager.default.fileExists(atPath: file.path), "flags: cookie jar off → no cookies.json written")
        Feature.cookieJar.set(true)
        let jar = CookieJar(file: file)
        _ = run(spec, jar: jar)
        check(jar.header(for: URL(string: "https://api.test/")!) == "sid=abc", "flags: cookie jar on → cookie kept")

        // Runner data off: the row is ignored
        var dataSpec = spec
        dataSpec.url = "https://api.test/{{card}}"
        let row = RunDataRow(values: ["card": "8600"], json: #"{"card":"8600"}"#, keys: ["card"])
        check(run(dataSpec, data: row).sent?.url == "https://api.test/8600", "flags: data row used while on")
        Feature.runnerData.set(false)
        check(run(dataSpec, data: row).sent?.url.contains("8600") != true, "flags: runner data off → row ignored")
        Feature.runnerData.set(true)

        // Online / Offline off: always online
        let wasOnline = NetworkMode.isOnline
        defer { NetworkMode.isOnline = wasOnline }
        NetworkMode.isOnline = false
        check(NetworkMode.blockReason(host: "api.example.com") != nil, "flags: Offline blocks outside hosts")
        Feature.networkMode.set(false)
        check(NetworkMode.blockReason(host: "api.example.com") == nil, "flags: mode off → Postix works online")
        Feature.networkMode.set(true)

        // Certificates & Proxy off: system defaults
        let t = URLSessionTransport(network: NetworkConfig(file: nil, vault: MemoryVault()))
        check(t.network != nil, "flags: certificates & proxy used while on")
        Feature.certificatesProxy.set(false)
        check(t.network == nil, "flags: certificates & proxy off → system defaults")
        Feature.certificatesProxy.set(true)
    }
}
