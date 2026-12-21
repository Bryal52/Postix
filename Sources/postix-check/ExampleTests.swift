import CryptoKit
import Foundation
import PostixCore

extension Tests {
    /// Saved response examples, their Postman round trip, and the mock server.
    static func exampleTests() {
        exampleModelTests()
        mockMatcherTests()
        mockServerTests()
    }

    static func sampleExampleCollection() -> RequestCollection {
        var users = SavedRequest(name: "Get user", spec: RequestSpec())
        users.spec.method = "GET"; users.spec.url = "{{baseUrl}}/users/{{id}}"
        func ex(_ name: String, _ url: String, _ status: Int, _ body: String, method: String = "GET") -> ResponseExample {
            ResponseExample(name: name, request: .init(method: method, url: url), status: status,
                            headers: [Header("Content-Type", "application/json"), Header("X-Mock-Test", "yes"), Header("Content-Encoding", "gzip")],
                            body: Data(body.utf8))
        }
        users.examples = [ex("200 OK", "{{baseUrl}}/users/{{id}}", 200, #"{"id":1,"name":"Ann"}"#),
                          ex("Not found", "{{baseUrl}}/users/{{id}}", 404, #"{"error":"no user"}"#)]
        var me = SavedRequest(name: "Me", spec: RequestSpec())
        me.spec.url = "https://api.example.com/users/me"
        me.examples = [ex("Me", "https://api.example.com/users/me", 200, #"{"me":true}"#)]
        var search = SavedRequest(name: "Search", spec: RequestSpec())
        search.spec.url = "{{baseUrl}}/search?q=cats"
        search.examples = [ex("Cats", "{{baseUrl}}/search?q=cats", 200, "cats"), ex("Dogs", "{{baseUrl}}/search?q=dogs", 200, "dogs")]
        var create = SavedRequest(name: "Create", spec: RequestSpec())
        create.spec.method = "POST"; create.spec.url = "{{baseUrl}}/orders/:orderId/items"
        create.examples = [ex("Created", "{{baseUrl}}/orders/:orderId/items", 201, "{}", method: "POST")]
        return RequestCollection(name: "Mock-COLL", items: [.request(users), .folder(Folder(name: "F", items: [.request(me), .request(search)])), .request(create)])
    }

    static func exampleModelTests() {
        // Old files (no "examples" key) still load
        let old = #"{"id":"5B3C1D8E-0000-4000-8000-000000000001","name":"Old","spec":\#(String(decoding: try! JSONEncoder().encode(RequestSpec()), as: UTF8.self)),"scripts":{"pre":"","post":""}}"#
        let decoded = try? JSONDecoder().decode(SavedRequest.self, from: Data(old.utf8))
        check(decoded?.name == "Old" && decoded?.examples.isEmpty == true, "examples: a request saved before examples existed still loads")
        let plain = (try? JSONEncoder().encode(SavedRequest(name: "N", spec: RequestSpec()))).map { String(decoding: $0, as: UTF8.self) } ?? ""
        check(!plain.contains("examples"), "examples: a request without examples writes no key (files stay as before)")

        // Encode/decode round trip, binary and capped bodies
        let c = sampleExampleCollection()
        let back = (try? JSONEncoder().encode(c)).flatMap { try? JSONDecoder().decode(RequestCollection.self, from: $0) }
        check(back == c && back?.allExamples.count == 6, "examples: survive saving and loading")
        let bin = ResponseExample(name: "b", request: .init(method: "GET", url: "/"), status: 200, headers: [], body: Data([0xFF, 0x00, 0xFE]))
        check(bin.binary && bin.bodyData == Data([0xFF, 0x00, 0xFE]), "examples: binary bodies are kept byte for byte")
        let big = ResponseExample(name: "big", request: .init(method: "GET", url: "/"), status: 200, headers: [],
                                  body: Data(repeating: 0x61, count: ResponseExample.bodyLimit + 10))
        check(big.truncated && big.bodyData.count == ResponseExample.bodyLimit, "examples: bodies over 1 MB are cut and marked")
        check(!ResponseExample(name: "s", request: .init(method: "GET", url: "/"), status: 200, headers: [], body: Data("hi".utf8)).truncated,
              "examples: small bodies are not marked as cut")

        // The request part keeps the template, not resolved values
        var spec = RequestSpec(); spec.method = "POST"; spec.url = "{{baseUrl}}/pay"
        spec.headers = [KV("Authorization", "Bearer {{token}}"), KV("X-Off", "1", enabled: false)]
        spec.body.mode = .raw; spec.body.raw = #"{"amount":{{amount}}}"#
        let tr = ResponseExample.Request(spec: spec)
        check(tr.url == "{{baseUrl}}/pay" && tr.headers == [Header("Authorization", "Bearer {{token}}")] && tr.body == #"{"amount":{{amount}}}"#,
              "examples: the saved request keeps {{variables}} unresolved and skips disabled headers")

        // Duplicating a request gives its examples new ids
        var dupColl = c
        let firstId = c.allRequests[0].id
        if let copyId = dupColl.duplicate(firstId), case .request(let copy)? = dupColl.item(copyId) {
            check(Set(copy.examples.map(\.id)).isDisjoint(with: Set(c.allRequests[0].examples.map(\.id))), "examples: duplicated request gets fresh example ids")
        } else { expect(false, "examples: duplicate request") }

        // Rename and delete inside the collection
        var edit = c
        let eid = c.allExamples[1].example.id
        edit.updateExample(eid) { $0?.name = "Renamed" }
        check(edit.allExamples[1].example.name == "Renamed", "examples: rename in place")
        edit.updateExample(eid) { $0 = nil }
        check(edit.allExamples.count == 5 && !edit.allExamples.contains { $0.example.id == eid }, "examples: delete")

        // Postman v2.1: examples go to the item's "response" array and come back
        let json = (try? c.postmanJSON()) ?? Data()
        let obj = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
        let firstItem = (obj?["item"] as? [[String: Any]])?.first
        let resp = (firstItem?["response"] as? [[String: Any]])?.first
        check(resp?["code"] as? Int == 200 && resp?["name"] as? String == "200 OK" && (resp?["originalRequest"] as? [String: Any])?["url"] as? String == "{{baseUrl}}/users/{{id}}"
              && (resp?["header"] as? [[String: Any]])?.first?["key"] as? String == "Content-Type" && resp?["body"] as? String == #"{"id":1,"name":"Ann"}"#
              && (resp?["status"] as? String)?.isEmpty == false,
              "examples: exported as Postman's response array (name, code, status, header, body, originalRequest)")
        let again = try? RequestCollection(postman: json)
        let a = again?.allExamples.map { [$0.example.name, "\($0.example.status)", $0.example.body, $0.example.request.url, $0.example.request.method] } ?? []
        let b = c.allExamples.map { [$0.example.name, "\($0.example.status)", $0.example.body, $0.example.request.url, $0.example.request.method] }
        check(a == b && again?.allExamples.first?.example.headers == c.allExamples.first?.example.headers, "examples: Postman export → import round trip")
        let binColl: RequestCollection = { var r = SavedRequest(name: "B", spec: RequestSpec()); r.examples = [bin]; return RequestCollection(name: "B", items: [.request(r)]) }()
        let binBack = (try? binColl.postmanJSON()).flatMap { try? RequestCollection(postman: $0) }
        check(binBack?.allExamples.first?.example.bodyData == Data([0xFF, 0x00, 0xFE]), "examples: binary example survives the Postman round trip")
        // A real Postman file (no ids, status text, url object)
        let pm = #"{"info":{"name":"P","schema":"https://schema.getpostman.com/json/collection/v2.1.0/collection.json"},"item":[{"name":"R","request":{"method":"GET","url":{"raw":"{{base}}/a"}},"response":[{"name":"Ok one","originalRequest":{"method":"GET","url":{"raw":"{{base}}/a?x=1"},"header":[]},"status":"OK","code":200,"_postman_previewlanguage":"json","header":[{"key":"Content-Type","value":"application/json"}],"body":"{\"a\":1}"}]}]}"#
        let pmc = try? RequestCollection(postman: Data(pm.utf8))
        check(pmc?.allExamples.first?.example.name == "Ok one" && pmc?.allExamples.first?.example.request.url == "{{base}}/a?x=1"
              && pmc?.allExamples.first?.example.body == #"{"a":1}"#, "examples: Postman's own response format imports")

        // Examples live inside collection files, so data-file encryption covers them
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-ex-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        var ws = Workspace()
        var secret = c
        secret.updateExample(c.allExamples[0].example.id) { $0?.body = "EXAMPLE-BODY-SECRET-42" }
        ws.collections = [secret]
        let key = SymmetricKey(size: .bits256)
        try? WorkspaceStore(directory: dir, vault: MemoryVault(), fileKey: key).save(ws)
        let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "json" }
        let raw = files.map { String(decoding: (try? Data(contentsOf: $0)) ?? Data(), as: UTF8.self) }.joined()
        check(!files.isEmpty && !raw.contains("EXAMPLE-BODY-SECRET-42") && !raw.contains("Not found"), "examples: encrypted with the collection file")
        let loaded = WorkspaceStore(directory: dir, vault: MemoryVault(), fileKey: key).load().0
        check(loaded.collections.first?.allExamples.first?.example.body == "EXAMPLE-BODY-SECRET-42", "examples: read back from the encrypted file")
    }

    static func mockMatcherTests() {
        let m = MockMatcher(collection: sampleExampleCollection())
        func get(_ target: String, _ method: String = "GET", _ headers: [Header] = []) -> MockMatcher.Reply { m.match(method: method, target: target, headers: headers) }

        let r = get("/users/42")
        check(r.status == 200 && r.body == Data(#"{"id":1,"name":"Ann"}"#.utf8) && r.exampleName == "200 OK", "mock: {{var}} segment matches any value; first example wins a tie")
        check(r.headers.contains(Header("X-Mock-Test", "yes")) && r.headers.contains(Header("Content-Length", "21"))
              && !r.headers.contains { $0.name == "Content-Encoding" }, "mock: example headers served, Content-Length fixed, Content-Encoding dropped")
        check(get("/users/me").exampleName == "Me", "mock: literal segment beats a variable one; host is ignored")
        check(get("/users/42", "GET", [Header("x-mock-response-name", "not found")]).status == 404
              && get("/users/42", "GET", [Header("X-Mock-Response-Name", "Not found")]).exampleName == "Not found",
              "mock: x-mock-response-name picks an example by name")
        check(get("/search?q=dogs").exampleName == "Dogs" && get("/search?q=cats").exampleName == "Cats", "mock: the example whose query matches is preferred")
        check(get("/search").exampleName == "Cats", "mock: without a query the first example is used")
        check(get("/orders/7/items", "POST").status == 201, "mock: :param segment matches any value")
        check(get("/orders/7/items", "GET").status == 404, "mock: the method must match")
        check(get("/users/42", "HEAD").status == 200 && get("/users/42", "HEAD").body.isEmpty, "mock: HEAD uses the GET example without a body")
        check(get("/users%2F42").status == 404 && get("/users/%41nn").status == 200, "mock: percent-encoded paths are decoded per segment")

        let miss = get("/nope")
        let o = (try? JSONSerialization.jsonObject(with: miss.body)) as? [String: Any]
        let routes = o?["routes"] as? [String] ?? []
        check(miss.status == 404 && miss.exampleName == nil && (o?["error"] as? String)?.contains("GET /nope") == true
              && routes.contains("GET /users/{{id}} → 200 (200 OK)") && routes.contains("POST /orders/:orderId/items → 201 (Created)") && routes.count == 6,
              "mock: no match → 404 JSON listing the routes: \(routes)")
        let empty = MockMatcher(collection: RequestCollection(name: "E")).match(method: "GET", target: "/", headers: [])
        check(empty.status == 404 && String(decoding: empty.body, as: UTF8.self).contains("Save as Example"), "mock: empty collection explains how to add examples")
    }

    static func mockServerTests() {
        let server = MockServer(collection: sampleExampleCollection())
        var port = MockServer.freePort(from: 4010)
        check(port >= 4010, "mock server: finds a free port from 4010")
        let hits = HitBox()
        server.onHit = { hits.add($0) }
        // A listener stopped a moment ago (an earlier test, another app) can still hold a port: take the next free one.
        var started = false, lastError: Error?
        for _ in 0..<5 where !started {
            do { try server.start(port: port); started = true } catch { lastError = error; port = MockServer.freePort(from: port + 1) }
        }
        guard started else { expect(false, "mock server: starts: \(lastError.map { "\($0)" } ?? "?")"); return }
        defer { server.stop() }
        check(!MockServer.isFree(port), "mock server: the port is taken while running")
        let other = MockServer(collection: RequestCollection(name: "x"))
        do { try other.start(port: port); expect(false, "mock server: a busy port is refused"); other.stop() }
        catch { check((error as? MockServerError) == .portInUse(port), "mock server: a busy port is refused with a clear error") }

        // Through Postix's own transport, keep-alive included
        func send(_ path: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) -> HTTPResponse? {
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!, timeoutInterval: 10)
            req.httpMethod = method; req.httpBody = body
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let r = req
            return wait { try? await URLSessionTransport().send(r, options: .init()) }
        }
        let a = send("/users/42")
        check(a?.status == 200 && a?.body == Data(#"{"id":1,"name":"Ann"}"#.utf8) && a?.header("X-Mock-Test") == "yes" && a?.header("Content-Type") == "application/json",
              "mock server: status, headers and body served byte for byte")
        let b = send("/orders/9/items", method: "POST", headers: ["Content-Type": "application/json"], body: Data(#"{"qty":2}"#.utf8))
        check(b?.status == 201, "mock server: POST with a body")
        check(send("/users/1", headers: ["x-mock-response-name": "Not found"])?.status == 404, "mock server: x-mock-response-name over HTTP")
        let miss = send("/missing")
        check(miss?.status == 404 && String(decoding: miss?.body ?? Data(), as: UTF8.self).contains("routes"), "mock server: unknown route → 404 with routes")

        // Raw socket: two requests on one connection (keep-alive), then Connection: close
        let raw = rawExchange(port: port, "GET /users/me HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\nGET /search?q=dogs HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
        check(raw.components(separatedBy: "HTTP/1.1 200").count == 3 && raw.contains(#"{"me":true}"#) && raw.hasSuffix("dogs"),
              "mock server: keep-alive serves two requests on one connection")

        // New examples are served without a restart
        var c2 = sampleExampleCollection()
        var extra = SavedRequest(name: "Health", spec: RequestSpec()); extra.spec.url = "/health"
        extra.examples = [ResponseExample(name: "up", request: .init(method: "GET", url: "/health"), status: 200, headers: [], body: Data("up".utf8))]
        c2.items.append(.request(extra))
        server.update(collection: c2)
        check(send("/health").map { String(decoding: $0.body, as: UTF8.self) } == "up", "mock server: picks up new examples while running")

        let log = hits.all
        check(log.count >= 6 && log.contains { $0.method == "POST" && $0.path == "/orders/9/items" && $0.status == 201 && $0.example == "Created" }
              && log.contains { $0.path == "/missing" && $0.example == nil }, "mock server: every request is logged with its example")
        server.stop()
        check(!server.isRunning && send("/users/1") == nil, "mock server: stops and frees the port")
        check(MockServer.isFree(port), "mock server: port free after stop")
    }

    static func rawExchange(port: Int, _ text: String) -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return "" }
        defer { close(fd) }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET); addr.sin_port = in_port_t(UInt16(port).bigEndian); addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 } }
        guard ok else { return "" }
        _ = text.withCString { send(fd, $0, strlen($0), 0) }
        var out = Data(); var buf = [UInt8](repeating: 0, count: 4096)
        while true { let n = recv(fd, &buf, buf.count, 0); if n <= 0 { break }; out.append(buf, count: n) }
        return String(decoding: out, as: UTF8.self)
    }

    final class HitBox: @unchecked Sendable {
        private var hits: [MockHit] = []
        private let lock = NSLock()
        func add(_ h: MockHit) { lock.lock(); hits.append(h); lock.unlock() }
        var all: [MockHit] { lock.lock(); defer { lock.unlock() }; return hits }
    }
}
