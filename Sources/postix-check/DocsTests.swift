import Foundation
import PostixCore

extension Tests {
    static func docsTests() {
        // MARK: Markdown
        let md = Markdown.html
        check(md("# Title\nText **bold** and *it* and `code`") == "<h1>Title</h1>\n<p>Text <strong>bold</strong> and <em>it</em> and <code>code</code></p>",
              "docs md: heading, bold, italic, code: \(md("# Title\nText **bold** and *it* and `code`"))")
        check(md("- one\n- two\n\n1. a\n2. b") == "<ul><li>one</li><li>two</li></ul>\n<ol><li>a</li><li>b</li></ol>", "docs md: lists")
        check(md("```json\n{\"a\": \"<b>\"}\n```") == "<pre><code class=\"language-json\">{&quot;a&quot;: &quot;&lt;b&gt;&quot;}</code></pre>", "docs md: fenced code escaped")
        let table = md("| Name | Type |\n|---|:---:|\n| id | int |")
        check(table == "<table><thead><tr><th>Name</th><th style=\"text-align:center\">Type</th></tr></thead><tbody><tr><td>id</td><td style=\"text-align:center\">int</td></tr></tbody></table>",
              "docs md: table: \(table)")
        check(md("[docs](https://ex.test/a?b=1&c=2)") == "<p><a href=\"https://ex.test/a?b=1&amp;c=2\" target=\"_blank\" rel=\"noopener noreferrer\">docs</a></p>", "docs md: link")
        check(md("[x](javascript:alert(1))") == "<p>x)</p>" || !md("[x](javascript:alert(1))").contains("href"), "docs md: javascript: links dropped")
        check(md("<script>alert(1)</script> & \"q\"") == "<p>&lt;script&gt;alert(1)&lt;/script&gt; &amp; &quot;q&quot;</p>", "docs md: raw HTML is text")
        check(md("> quote\n\n---\n~~old~~") == "<blockquote><p>quote</p></blockquote>\n<hr>\n<p><del>old</del></p>", "docs md: quote, rule, strike")
        check(md("snake_case_name stays") == "<p>snake_case_name stays</p>", "docs md: underscores inside words")
        check(md("line one  \nline two") == "<p>line one<br>\nline two</p>", "docs md: hard break")
        check(md("[a\" onmouseover=\"x](https://ex.test)").contains("&quot;") && !md("[a\" onmouseover=\"x](https://ex.test)").contains("\" onmouseover"),
              "docs md: quotes can't break out of attributes")

        // MARK: Secrets helpers
        check(CollectionDocs.maskJSON(#"{"login":"ann","password":"p@ss","pin":1234,"accessToken":"{{token}}","n":{"api_key":"k"}}"#)
              == #"{"login":"ann","password":"<hidden>","pin":"<hidden>","accessToken":"{{token}}","n":{"api_key":"<hidden>"}}"#,
              "docs: JSON secret fields hidden, references kept: \(CollectionDocs.maskJSON(#"{"password":"p@ss","pin":1234}"#))")

        // MARK: A collection with everything
        var login = RequestSpec()
        login.method = "POST"
        login.url = "{{baseUrl}}/v1/login?client=mobile&api_key=LIVEKEY123"
        login.headers = [KV("Content-Type", "application/json"), KV("X-Api-Key", "HEADERKEY999"), KV("Cookie", "sid=COOKIE777"), KV("X-Trace", "{{trace}}")]
        login.body.mode = .raw; login.body.language = .json
        login.body.raw = #"{"username":"ann","password":"RAWPASS42","device":"{{device}}"}"#
        login.auth.type = .basic; login.auth.username = "ann"; login.auth.password = "BASICPASS55"
        var r1 = SavedRequest(name: "Log in <script>alert('x')</script>", spec: login)
        r1.description = "Signs in. Returns a **token**.\n\n| Field | Meaning |\n|---|---|\n| token | session |"
        var ex = ResponseExample(name: "200 OK", request: .init(method: "POST", url: "{{baseUrl}}/v1/login?api_key=EXKEY321",
                                                                     headers: [Header("Authorization", "Bearer EXAMPLEBEARER")], body: #"{"password":"EXPASS"}"#),
                                 status: 200, headers: [Header("Content-Type", "application/json"), Header("Set-Cookie", "sid=SETCOOKIE88")],
                                 body: Data(#"{"user":{"id":7,"name":"Ann & Co"},"access_token":"RESPTOKEN66"}"#.utf8))
        ex.durationMs = 12
        r1.examples = [ex]
        var get = RequestSpec()
        get.url = "{{baseUrl}}/v1/orders/:orderId?expand=items"
        get.auth.type = .bearer; get.auth.token = "BEARERLIVE11"
        let r2 = SavedRequest(name: "Order", spec: get)
        var key = RequestSpec(); key.url = "{{baseUrl}}/v1/rates"
        key.auth.type = .apiKey; key.auth.apiKey = "X-Key"; key.auth.apiValue = "{{rateKey}}"
        let r3 = SavedRequest(name: "Rates", spec: key)
        var folder = Folder(name: "Auth & \"Orders\"", items: [.request(r1), .request(r2)])
        folder.description = "Everything about *signing in*."
        var coll = RequestCollection(name: "Shop <API>", variables: [KV("baseUrl", "https://api.shop.test"), KV("adminToken", "COLLTOKEN33")],
                                     items: [.folder(folder), .request(r3)])
        coll.description = "# Shop\nThe API for the **mobile app**."
        let env = RequestEnvironment(name: "Dev", values: [EnvVariable("device", "iphone-15"), EnvVariable("rateKey", "ENVRATEKEY44"),
                                                           EnvVariable("trace", "SECRETTRACE22", type: .secret)])

        let plain = CollectionDocs.html(coll, options: .init(environment: env))
        var filledOpts = CollectionDocs.Options(environment: env, fillValues: true)
        filledOpts.generated = Date(timeIntervalSince1970: 1_800_000_000)
        let filled = CollectionDocs.html(coll, options: filledOpts)
        let secrets = ["LIVEKEY123", "HEADERKEY999", "COOKIE777", "RAWPASS42", "BASICPASS55", "EXKEY321", "EXAMPLEBEARER", "EXPASS",
                       "SETCOOKIE88", "RESPTOKEN66", "BEARERLIVE11", "ENVRATEKEY44", "SECRETTRACE22", "COLLTOKEN33",
                       Data("ann:BASICPASS55".utf8).base64EncodedString()]
        for (name, page) in [("plain", plain), ("filled", filled)] {
            let leaked = secrets.filter { page.contains($0) }
            check(leaked.isEmpty, "docs (\(name)): no secret in the page: \(leaked)")
            check(!page.contains("<script>alert") && page.contains("Log in &lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;"), "docs (\(name)): names escaped")
            check(page.contains("Shop &lt;API&gt;") && page.contains("Auth &amp; &quot;Orders&quot;"), "docs (\(name)): collection and folder names escaped")
            check(page.hasPrefix("<!DOCTYPE html>") && !page.contains("http://cdn") && !page.contains("https://cdn") && !page.contains("<link "),
                  "docs (\(name)): self-contained, no CDN")
            check(page.components(separatedBy: "<article class=\"req\"").count - 1 == 3, "docs (\(name)): every request documented")
            check(page.contains("RESPTOKEN66") == false && page.contains("&quot;Ann &amp; Co&quot;"), "docs (\(name)): example body shown, escaped")
            check(page.contains("<td><code>Set-Cookie</code></td><td>&lt;hidden&gt;</td>"), "docs (\(name)): Set-Cookie hidden")
            check(page.contains("Path variables") && page.contains(":orderId"), "docs (\(name)): path variables")
            check(page.contains("<strong>mobile app</strong>") && page.contains("<em>signing in</em>") && page.contains("<th>Field</th>"),
                  "docs (\(name)): descriptions rendered")
            check(page.contains(">cURL<") && page.contains(">Java<") && page.contains(">JavaScript<") && page.contains(">Python<"), "docs (\(name)): snippet tabs")
            check(page.contains("{{rateKey}}") || page.contains("&lt;api-key&gt;"), "docs (\(name)): api key value as reference")
        }
        check(plain.contains("{{baseUrl}}/v1/orders") && !plain.contains("https://api.shop.test/v1/orders"), "docs: variables kept by default")
        check(filled.contains("https://api.shop.test/v1/orders") && filled.contains("iphone-15"), "docs: values filled when asked")
        check(filled.contains("{{trace}}") && filled.contains("{{rateKey}}"), "docs: secret and credential variables never filled")
        check(filled.contains("Environment: <b>Dev</b> · values filled in") && filled.contains("Generated 15 Jan 2027"), "docs: header meta: \(filled.contains("Generated"))")
        check(filled.contains("<td><code>adminToken</code></td><td><span class=\"secret\">secret</span>"), "docs: secret-looking collection variable marked secret")

        // MARK: gRPC requests: shown as calls, no HTTP code samples
        var gs = RequestSpec()
        gs.method = "GRPC"
        var g = GrpcSpec()
        g.url = "{{grpcHost}}"; g.method = "shop.v1.Orders/Create"
        g.metadata = [KV("authorization", "Bearer GRPCSECRET1"), KV("x-request-id", "{{rid}}")]
        g.message = "{\"sku\":\"A-1\",\"pin\":\"GRPCPIN2\"}\n---\n{\"sku\":\"B-2\"}"
        gs.grpc = g
        let gr = SavedRequest(name: "Create (gRPC)", spec: gs)
        let gc = RequestCollection(name: "RPC", variables: [KV("grpcHost", "localhost:50051")], items: [.request(gr)])
        let gp = CollectionDocs.html(gc, options: .init(fillValues: true))
        check(gp.contains("m m-grpc\">gRPC</span>Create (gRPC)") && gp.contains("shop.v1.Orders") && gp.contains("<td><code>Method</code></td><td>Create</td>"),
              "docs: gRPC call documented with service and method")
        check(!gp.contains("class=\"tabs\"") && !gp.contains("curl "), "docs: no HTTP code samples for gRPC")
        check(!gp.contains("GRPCSECRET1") && !gp.contains("GRPCPIN2") && gp.contains("{{rid}}"), "docs: gRPC metadata and message secrets hidden")
        check(gp.contains("Messages <span class=\"count\">2</span>"), "docs: client-streaming messages listed")

        // MARK: Postman round trip keeps descriptions
        if let data = try? coll.postmanJSON(), let back = try? RequestCollection(postman: data) {
            check(back.description == coll.description, "docs: collection description survives Postman export/import")
            if case .folder(let f)? = back.items.first, case .request(let r)? = f.items.first {
                check(f.description == folder.description && r.description == r1.description, "docs: folder and request descriptions survive")
            } else { check(false, "docs: round trip shape") }
        } else { check(false, "docs: Postman round trip") }
        // Old files without the key still load
        let old = #"{"id":"\#(UUID().uuidString)","name":"Old","variables":[],"scripts":{"pre":"","post":""},"items":[{"folder":{"_0":{"id":"\#(UUID().uuidString)","name":"F","scripts":{"pre":"","post":""},"items":[]}}}]}"#
        let decodedOld = try? JSONDecoder().decode(RequestCollection.self, from: Data(old.utf8))
        check(decodedOld?.description == "" , "docs: collections saved before descriptions still open")
        if let enc = try? JSONEncoder().encode(coll), let dec = try? JSONDecoder().decode(RequestCollection.self, from: enc) {
            check(dec == coll, "docs: descriptions saved in the collection file")
        }

        // MARK: Big collection
        var big = RequestCollection(name: "Big")
        big.items = (1...30).map { f in
            .folder(Folder(name: "Folder \(f)", items: (1...400).map { i in
                var s = RequestSpec(); s.method = i % 3 == 0 ? "POST" : "GET"; s.url = "{{baseUrl}}/v\(f)/items/\(i)?page=1"
                if i % 3 == 0 { s.body.mode = .raw; s.body.raw = #"{"amount":\#(i),"currency":"UZS"}"# }
                return .request(SavedRequest(name: "Request \(f)-\(i)", spec: s))
            }))
        }
        let t0 = Date()
        let bigPage = CollectionDocs.html(big)
        let secs = Date().timeIntervalSince(t0)
        let mb = Double(bigPage.utf8.count) / 1_048_576
        print(String(format: "  docs for 12 000 requests: %.2f s, %.1f MB", secs, mb))
        check(secs < 12 && mb < 90, String(format: "docs: big collection in reasonable time and size (%.2f s, %.1f MB)", secs, mb))
    }
}
