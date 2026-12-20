import Foundation
import PostixCore

// postix-check --selftest              runs the core's tests
// postix-check run '<curl>' [pre.js] [post.js]   sends a request through the core and prints the result
let args = CommandLine.arguments
// The command-line tool and the tests predate Offline mode: they talk to the network as before.
// NetworkModeTests switches to Offline itself.
NetworkMode.isOnline = true
if args.contains("--selftest") { exit(Tests.run()) }
// postix-check --selftest-netmode      only the Online/Offline checks
if args.contains("--selftest-netmode") { Tests.networkModeTests(); print(Tests.failures == 0 ? "selftest-netmode: OK" : "selftest-netmode: \(Tests.failures) failure(s)"); exit(Tests.failures == 0 ? 0 : 1) }
// postix-check --selftest-network      only the certificate & proxy checks (local servers)
// postix-check --selftest-auth         only JWT, NTLM, cookies and runner data
if args.contains("--selftest-auth") { Tests.authMoreTests(); print(Tests.failures == 0 ? "selftest-auth: OK" : "selftest-auth: \(Tests.failures) failure(s)"); exit(Tests.failures == 0 ? 0 : 1) }
// postix-check --selftest-grpc         only the gRPC checks; --grpc-live host:port [tls-host:port] calls a running test server
if args.contains("--selftest-grpc") { Tests.grpcTests(); print(Tests.failures == 0 ? "selftest-grpc: OK" : "selftest-grpc: \(Tests.failures) failure(s)"); exit(Tests.failures == 0 ? 0 : 1) }
if let i = args.firstIndex(of: "--grpc-live"), i + 1 < args.count { exit(Tests.grpcLive(args[i + 1], tlsAddress: i + 2 < args.count ? args[i + 2] : nil)) }
if args.contains("--selftest-network") { Tests.networkTests(); print(Tests.failures == 0 ? "selftest-network: OK" : "selftest-network: \(Tests.failures) failure(s)"); exit(Tests.failures == 0 ? 0 : 1) }
if args.contains("--dump-snippets") {
    var f = RequestSpec(); f.method = "POST"; f.url = "https://u.test/up"
    f.body.mode = .formData; f.body.form = [KV("name", "a\"b"), KV("file", "/tmp/a.png", isFile: true)]
    // postix-check --dump-snippets <url>   a JSON POST with a query, a header and Bearer auth, for running the snippets
    if let i = args.firstIndex(of: "--dump-snippets"), i + 1 < args.count {
        f = RequestSpec(); f.method = "POST"; f.url = args[i + 1] + "?lang=x&q=a b"
        f.headers = [KV("X-Trace", "t-1")]
        f.auth.type = .bearer; f.auth.token = "AT-snippet"
        f.body.mode = .raw; f.body.language = .json; f.body.raw = "{\"name\": \"Ann \\\"Q\\\"\", \"city\": \"Ташкент\"}"
    }
    for l in SnippetLanguage.allCases { print("=== \(l.title)"); print(CodeGen.code(CodeRequest(f), l)) }
    exit(0)
}
// postix-check keychain             the real Keychain under a test service (add, update, remove, key)
if args.count >= 2, args[1] == "keychain" { exit(Tests.realKeychain()) }
// postix-check lock-fixture            prints the password file the Mac and Windows tests both open
if args.count >= 2, args[1] == "lock-fixture" {
    print((try? PasswordFile.lock(Data("Postix ✓ cross-platform".utf8), password: "correct horse 1", iterations: 20_000)) ?? "")
    exit(0)
}

// postix-check parse <file>           shows what a pasted curl turns into (method, URL, headers)
if args.count >= 3, args[1] == "parse" {
    let text = (try? String(contentsOfFile: args[2], encoding: .utf8)) ?? args[2]
    do {
        let spec = try RequestSpec(curl: RequestSpec.normalizePastedCurl(text))
        print("\(spec.method) \(spec.url)")
        print("auth: \(spec.auth.type) · body: \(spec.body.mode)")
        for h in spec.headers { print("  \(h.key): \(h.value.prefix(40))\(h.value.count > 40 ? "… (\(h.value.count))" : "")") }
        print("\(spec.headers.count) headers")
        exit(0)
    } catch { print("Error: \(error.localizedDescription)"); exit(1) }
}

// postix-check bench                  times the heavy paths (history file, JSON formatting) on worst-case data
if args.count >= 2, args[1] == "bench" { Bench.run(); exit(0) }

if args.count >= 3, args[1] == "run" {
    func file(_ i: Int) -> String { args.count > i ? ((try? String(contentsOfFile: args[i], encoding: .utf8)) ?? "") : "" }
    guard let spec = try? RequestSpec(curl: args[2]) else { print("Could not parse the curl command"); exit(2) }
    let runner = RequestRunner()
    let scripts = Scripts(pre: file(3), post: file(4))
    let ex = Tests.wait { await runner.run(.init(spec: spec, scripts: [scripts])) }
    if let s = ex.sent { print("→ \(s.method) \(s.url)") }
    if let r = ex.response {
        print("← \(r.status) · \(Int(r.durationMs)) ms · \(r.body.count) bytes")
        print(JSONFormat.pretty(String(decoding: r.body.prefix(4000), as: UTF8.self)))
    }
    if let e = ex.error { print("Error: \(e)") }
    for t in ex.tests { print("\(t.passed ? "✓" : "✗") \(t.name)\(t.error.map { " — " + $0 } ?? "")") }
    for l in ex.logs { print("console: \(l)") }
    exit(ex.error == nil ? 0 : 1)
}

print("usage: postix-check --selftest | parse <file> | run '<curl>' [pre.js] [post.js]")
exit(2)
