import Foundation
import PostixCore

// postix-check --selftest              runs the core's tests
// postix-check run '<curl>' [pre.js] [post.js]   sends a request through the core and prints the result
let args = CommandLine.arguments
if args.contains("--selftest") { exit(Tests.run()) }
// postix-check keychain             the real Keychain under a test service (add, update, remove, key)
if args.count >= 2, args[1] == "keychain" { exit(Tests.realKeychain()) }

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
