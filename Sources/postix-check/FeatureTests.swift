import CryptoKit
import Foundation
import PostixCore

extension Tests {
    /// OAuth 2.0, Digest, AWS Signature; code snippets; XML; importing OpenAPI/Swagger/Insomnia/HAR.
    static func featureTests() {
        authTests()
        codeGenTests()
        xmlTests()
        yamlTests()
        importTests()
        offlineTests()
        networkTests()
    }

    static func authTests() {
        // AWS Signature v4: AWS's published test suite, "get-vanilla"
        var r = CurlRequest(url: URL(string: "https://example.amazonaws.com/")!, method: "GET", headers: [])
        AWSSigV4.sign(&r, accessKey: "AKIDEXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", region: "us-east-1", service: "service",
                      date: ISO8601DateFormatter().date(from: "2015-08-30T12:36:00Z")!)
        expect(r.header("Authorization") == "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31",
               "AWS SigV4 matches AWS's get-vanilla vector: \(r.header("Authorization") ?? "nil")")
        var q = CurlRequest(url: URL(string: "https://example.amazonaws.com/?Param2=value2&Param1=value1")!, method: "GET", headers: [])
        AWSSigV4.sign(&q, accessKey: "AKIDEXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", region: "us-east-1", service: "service",
                      date: ISO8601DateFormatter().date(from: "2015-08-30T12:36:00Z")!)
        expect(q.header("Authorization")?.hasSuffix("Signature=b97d918cfa904a5beff61c982a1b6f458b799221646efd99d3219ec94cdf2500") == true,
               "AWS SigV4 matches get-vanilla-query-order-key-case: \(q.header("Authorization") ?? "nil")")

        // Digest: RFC 2617's example
        let c = DigestAuth.challenge(#"Digest realm="testrealm@host.com", qop="auth,auth-int", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093", opaque="5ccc069c403ebaf9f0171e9517f40e41""#)
        expect(c?.realm == "testrealm@host.com" && c?.qop == "auth" && c?.opaque == "5ccc069c403ebaf9f0171e9517f40e41", "digest challenge parsed")
        if let c {
            let h = DigestAuth.authorization(c, method: "GET", uri: "/dir/index.html", username: "Mufasa", password: "Circle Of Life", cnonce: "0a4f113b")
            expect(h.contains(#"response="6629fae49393a05397450978507c4ef1""#) && h.contains("nc=00000001") && h.contains(#"opaque="5ccc069c403ebaf9f0171e9517f40e41""#),
                   "digest response matches RFC 2617: \(h)")
        }

        // PKCE and the browser step
        let v = OAuth2.makeVerifier()
        let ch = OAuth2.challenge(v)
        expect(v.count == 64 && ch.count == 43 && !ch.contains("=") && !ch.contains("+") && !ch.contains("/"), "PKCE verifier and S256 challenge")
        expect(OAuth2.challenge("dBjftJeZ4CVP-mJ92K9yb0bJnZJpJb8qG6aztyAwFk9Bz4K") == OAuth2.base64urlForTests(SHA256.hash(data: Data("dBjftJeZ4CVP-mJ92K9yb0bJnZJpJb8qG6aztyAwFk9Bz4K".utf8))), "challenge = base64url(sha256)")
        var a = RequestAuth()
        a.type = .oauth2; a.oauthAuthURL = "https://id.test/authorize"; a.oauthTokenURL = "https://id.test/token"
        a.oauthClientId = "app 1"; a.oauthClientSecret = "s3cr&t"; a.oauthScope = "read write"
        let u = try? OAuth2.authorizationURL(a, state: "ST", verifier: v)
        expect(u?.absoluteString.contains("client_id=app%201") == true && u?.absoluteString.contains("code_challenge=\(ch)") == true
               && u?.absoluteString.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A53682%2Fcallback") == true && u?.absoluteString.contains("state=ST") == true,
               "authorization URL: \(u?.absoluteString ?? "nil")")
        expect((try? OAuth2.code(fromCallback: "http://127.0.0.1:53682/callback?code=C1&state=ST", state: "ST")) == "C1", "code from the redirect")
        expect((try? OAuth2.code(fromCallback: "http://127.0.0.1:53682/callback?code=C1&state=OTHER", state: "ST")) == nil, "a redirect with another state is refused")
        do { _ = try OAuth2.code(fromCallback: "http://x/cb?error=access_denied&error_description=No", state: "ST"); expect(false, "error redirect") }
        catch { expect(error.localizedDescription.contains("access_denied"), "the server's error is shown: \(error.localizedDescription)") }
        expect((try? OAuth2.authorizationURL({ var b = a; b.oauthAuthURL = "javascript:alert(1)"; return b }(), state: "S", verifier: nil)) == nil, "only http(s) auth URLs")

        // Client credentials on Send: fetched once, then reused; Authorization added; secrets in Basic header, not the body
        final class Counter: @unchecked Sendable { var token = 0; var api = 0; var lastTokenBody = ""; var lastTokenAuth = ""; var lastAPIAuth = "" }
        let n = Counter()
        let server = MockTransport { req in
            if req.url?.path == "/token" {
                n.token += 1
                n.lastTokenBody = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
                n.lastTokenAuth = req.value(forHTTPHeaderField: "Authorization") ?? ""
                let json = n.lastTokenBody.contains("refresh_token=R1") ? #"{"access_token":"T2","expires_in":3600}"# : #"{"access_token":"T\#(n.token)","expires_in":3600,"refresh_token":"R1","token_type":"Bearer"}"#
                return HTTPResponse(status: 200, headers: [], body: Data(json.utf8), durationMs: 1)
            }
            n.api += 1
            n.lastAPIAuth = req.value(forHTTPHeaderField: "Authorization") ?? ""
            if req.url?.path == "/digest" {
                if let h = req.value(forHTTPHeaderField: "Authorization"), h.hasPrefix("Digest ") {
                    return HTTPResponse(status: h.contains(#"username="Mufasa""#) && h.contains(#"uri="/digest?x=1""#) ? 200 : 403, headers: [], body: Data(), durationMs: 1)
                }
                return HTTPResponse(status: 401, headers: [Header("WWW-Authenticate", #"Digest realm="r", qop="auth", nonce="N1", algorithm=MD5"#)], body: Data(), durationMs: 1)
            }
            return HTTPResponse(status: 200, headers: [], body: Data(), durationMs: 1)
        }
        let store = VariableStore()
        store.set(.environment, "cid", "client-1")
        let runner = RequestRunner(store: store, transport: server)
        runner.oauthTokens = OAuthTokenStore()
        var spec = RequestSpec()
        spec.url = "https://api.test/me"
        spec.auth = a
        spec.auth.oauthGrant = .clientCredentials; spec.auth.oauthClientId = "{{cid}}"
        var ex = wait { [spec] in await runner.run(.init(spec: spec)) }
        expect(ex.error == nil && n.lastAPIAuth == "Bearer T1" && n.token == 1, "client credentials: token fetched and sent: \(ex.error ?? n.lastAPIAuth)")
        expect(n.lastTokenBody.contains("grant_type=client_credentials") && n.lastTokenBody.contains("scope=read%20write") && !n.lastTokenBody.contains("s3cr")
               && n.lastTokenAuth == "Basic " + Data("client-1:s3cr%26t".utf8).base64EncodedString(), "token request: grant, scope, client in Basic header: \(n.lastTokenBody) \(n.lastTokenAuth)")
        ex = wait { [spec] in await runner.run(.init(spec: spec)) }
        expect(n.token == 1 && n.lastAPIAuth == "Bearer T1", "the token is reused while valid")
        let key = OAuth2.tokenKey(OAuth2.resolved(spec.auth) { store.replaceIn($0) })
        var expired = runner.oauthTokens.token(for: key)!; expired.expiresAt = Date().addingTimeInterval(-5)
        runner.oauthTokens.set(expired, for: key)
        ex = wait { [spec] in await runner.run(.init(spec: spec)) }
        expect(n.lastTokenBody.contains("grant_type=refresh_token") && n.lastAPIAuth == "Bearer T2", "expired: refreshed with the refresh token: \(n.lastTokenBody)")
        expect(runner.oauthTokens.token(for: key)?.refreshToken == "R1", "the refresh token is kept when the answer has none")
        var code = spec; code.auth.oauthGrant = .authorizationCode
        ex = wait { [code] in await runner.run(.init(spec: code)) }
        expect(ex.error?.contains("Get New Access Token") == true && ex.sent == nil, "authorization code without a token: asks to get one, sends nothing")
        let bad = MockTransport { _ in HTTPResponse(status: 400, headers: [], body: Data(#"{"error":"invalid_client","error_description":"Unknown client"}"#.utf8), durationMs: 1) }
        let badRunner = RequestRunner(store: store, transport: bad); badRunner.oauthTokens = OAuthTokenStore()
        ex = wait { [spec] in await badRunner.run(.init(spec: spec)) }
        expect(ex.error == "OAuth 2.0 server: invalid_client: Unknown client", "the token server's error is shown: \(ex.error ?? "nil")")

        // Digest on Send: 401 challenge answered once
        var dg = RequestSpec(); dg.url = "https://api.test/digest?x=1"; dg.auth.type = .digest; dg.auth.username = "Mufasa"; dg.auth.password = "pw"
        ex = wait { [dg] in await runner.run(.init(spec: dg)) }
        expect(ex.response?.status == 200 && ex.sent?.headers.contains { $0.name == "Authorization" && $0.value.hasPrefix("Digest ") } == true, "digest: challenge answered: \(ex.response?.status ?? 0)")

        // AWS on Send
        var aws = RequestSpec(); aws.url = "https://api.test/x"; aws.auth.type = .awsV4; aws.auth.awsAccessKey = "AK"; aws.auth.awsSecretKey = "SK"
        ex = wait { [aws] in await runner.run(.init(spec: aws)) }
        expect(n.lastAPIAuth.hasPrefix("AWS4-HMAC-SHA256 Credential=AK/") && n.lastAPIAuth.contains("/us-east-1/execute-api/aws4_request"), "AWS signature added on Send: \(n.lastAPIAuth)")

        // Tokens on disk: sealed, nothing readable
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-oauth-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("oauth-tokens.bin")
        let k = SymmetricKey(size: .bits256)
        OAuthTokenStore(file: file, key: k).set(OAuthToken(accessToken: "SECRET-ACCESS", refreshToken: "SECRET-REFRESH"), for: "k1")
        let raw = (try? Data(contentsOf: file)) ?? Data()
        expect(SealedFile.isSealed(raw) && !String(decoding: raw, as: UTF8.self).contains("SECRET"), "OAuth tokens are encrypted on disk")
        expect(OAuthTokenStore(file: file, key: k).token(for: "k1")?.refreshToken == "SECRET-REFRESH", "tokens load back with the key")
        expect(OAuthTokenStore(file: file, key: SymmetricKey(size: .bits256)).token(for: "k1") == nil, "another key reads nothing")
        try? FileManager.default.removeItem(at: dir)

        // Old files without the new fields; only the used fields are written
        let old = try? JSONDecoder().decode(RequestAuth.self, from: Data(#"{"type":"bearer","token":"t","username":"","password":"","apiKey":"","apiValue":"","apiInHeader":true}"#.utf8))
        expect(old?.type == .bearer && old?.token == "t" && old?.oauthCallbackURL == OAuth2.defaultCallback && old?.awsRegion == "us-east-1", "old auth JSON still reads")
        let future = try? JSONDecoder().decode(RequestAuth.self, from: Data(#"{"type":"hawk"}"#.utf8))
        expect(future?.type == AuthType.none, "an unknown auth type reads as none")
        let back = try? JSONDecoder().decode(RequestAuth.self, from: JSONEncoder().encode(spec.auth))
        expect(back == spec.auth, "OAuth settings survive save and load")
        let written = String(decoding: (try? JSONEncoder().encode(spec.auth)) ?? Data(), as: UTF8.self)
        expect(!written.contains("aws") && written.contains("oauthTokenURL"), "only the auth type's fields are written")

        // Postman export → import keeps the new auth types
        for t in [AuthType.oauth2, .digest, .awsV4] {
            var s = RequestSpec(); s.url = "https://x.io"; s.auth = spec.auth; s.auth.type = t; s.auth.username = "u"; s.auth.password = "p"
            s.auth.awsAccessKey = "AK"; s.auth.awsRegion = "eu-west-1"
            let col = RequestCollection(name: "A", items: [.request(SavedRequest(name: "r", spec: s))])
            let again = (try? col.postmanJSON()).flatMap { try? RequestCollection(postman: $0) }
            let a2 = again?.allRequests.first?.spec.auth
            let same: Bool
            switch t {
            case .oauth2: same = a2?.type == .oauth2 && a2?.oauthTokenURL == s.auth.oauthTokenURL && a2?.oauthGrant == .clientCredentials && a2?.oauthClientId == "{{cid}}"
            case .digest: same = a2?.type == .digest && a2?.username == "u" && a2?.password == "p"
            default: same = a2?.type == .awsV4 && a2?.awsAccessKey == "AK" && a2?.awsRegion == "eu-west-1"
            }
            expect(same, "Postman export and import keep \(t.title)")
        }
    }

    static func codeGenTests() {
        var s = RequestSpec()
        s.method = "POST"; s.url = "{{base}}/pay?x=1"
        s.headers = [KV("X-Id", "7"), KV("Off", "1", enabled: false)]
        s.auth.type = .bearer; s.auth.token = "{{token}}"
        s.body.mode = .raw; s.body.language = .json; s.body.raw = "{\n  \"amount\": \"10\\\"\"\n}"
        let fill: (String) -> String = { $0.replacingOccurrences(of: "{{base}}", with: "https://api.test").replacingOccurrences(of: "{{token}}", with: "T") }
        let r = CodeRequest(s, fill: fill)
        expect(r.url == "https://api.test/pay?x=1" && r.headers.contains(.init(key: "Authorization", value: "Bearer T")) && !r.headers.contains { $0.key == "Off" }
               && r.headers.contains(.init(key: "Content-Type", value: "application/json")), "code request: variables, auth, content type, disabled headers")
        let keep = CodeRequest(s)
        expect(keep.url == "{{base}}/pay?x=1", "variables kept when not filled")
        for lang in SnippetLanguage.allCases {
            let code = CodeGen.code(r, lang)
            expect(code.contains("api.test") && code.contains("Bearer T") && code.contains("amount"), "\(lang.title): URL, auth and body present")
        }
        let ok = CodeGen.code(r, .javaOkHttp)
        expect(ok.contains(#".addHeader("Authorization", "Bearer T")"#) && ok.contains(#".method("POST", body)"#)
               && ok.contains(#"RequestBody.create("{\n  \"amount\": \"10\\\"\"\n}", mediaType)"#), "OkHttp snippet escapes the body: \(ok)")
        expect(CodeGen.code(r, .pythonRequests).contains(#"response = requests.request("POST", url, headers=headers, data=payload.encode("utf-8"))"#), "Python snippet")
        expect(CodeGen.code(r, .curl).hasPrefix("curl --location --request POST 'https://api.test/pay?x=1'"), "cURL snippet")
        expect(CodeGen.code(r, .http).hasPrefix("POST /pay?x=1 HTTP/1.1\nHost: api.test"), "HTTP snippet")
        var f = RequestSpec(); f.method = "POST"; f.url = "https://u.test/up"
        f.body.mode = .formData; f.body.form = [KV("name", "a\"b"), KV("file", "/tmp/a.png", isFile: true)]
        let fr = CodeRequest(f)
        expect(CodeGen.code(fr, .go).contains("writer.CreateFormFile(\"file\", filepath.Base(\"/tmp/a.png\"))") && CodeGen.code(fr, .go).contains("\"mime/multipart\""), "Go multipart")
        expect(CodeGen.code(fr, .curl).contains("--form 'file=@\"/tmp/a.png\"'") && CodeGen.code(fr, .curl).contains("--form-string 'name=a\"b'"), "cURL form keeps text out of @file reading")
        expect(CodeGen.code(fr, .swift).contains(#"name=\"name\"\r\n\r\n".utf8))"#) && CodeGen.code(fr, .swift).contains(#"body.append(Data("a\"b".utf8))"#), "Swift multipart escapes")
        var d = RequestSpec(); d.url = "https://d.test"; d.auth.type = .digest; d.auth.username = "u"
        expect(CodeGen.code(CodeRequest(d), .pythonRequests).hasPrefix("# Digest Auth"), "Digest is noted in a comment")
        var o = RequestSpec(); o.url = "https://o.test"; o.auth.type = .oauth2
        expect(CodeRequest(o, oauthToken: "TOK").headers.contains(.init(key: "Authorization", value: "Bearer TOK")), "OAuth 2.0 snippet uses the current token")
        // Found by hand: curl and Java's URI refused "q=a b"; Send encodes it, so the snippets must too.
        var sp = RequestSpec(); sp.method = "POST"; sp.url = "https://s.test/p ath?q=a b&city=Ташкент&{{k}}=%20x\"y"
        sp.body.mode = .raw; sp.body.raw = "Ташкент"
        let sr = CodeRequest(sp)
        expect(sr.url == "https://s.test/p%20ath?q=a%20b&city=%D0%A2%D0%B0%D1%88%D0%BA%D0%B5%D0%BD%D1%82&{{k}}=%20x%22y", "snippet URL is encoded, %XX and {{variables}} kept: \(sr.url)")
        expect(CodeGen.code(sr, .http).contains("Content-Length: 14\n\nТашкент"), "HTTP snippet has Content-Length in bytes")
    }

    static func xmlTests() {
        let x = #"<?xml version="1.0"?><a x="1>2"><b>t &amp; u</b><c/><d><e>1</e><e>2</e></d><!-- note --><f><![CDATA[<raw>]]></f></a>"#
        let p = XMLFormat.pretty(x)
        expect(p == """
            <?xml version="1.0"?>
            <a x="1>2">
              <b>t &amp; u</b>
              <c/>
              <d>
                <e>1</e>
                <e>2</e>
              </d>
              <!-- note -->
              <f><![CDATA[<raw>]]></f>
            </a>
            """, "XML pretty: \(p ?? "nil")")
        expect(XMLFormat.pretty("<!DOCTYPE html><html><br></html>") == nil && XMLFormat.pretty("<a><b></a>") == nil && XMLFormat.pretty("{\"a\":1}") == nil,
               "HTML, broken XML and JSON are left alone")
        // xml2Json in scripts
        let store = VariableStore()
        let engine = ScriptEngine(pre: "", post: #"""
            const j = xml2Json(responseBody);
            pm.environment.set("first", j.order.item[0]);
            pm.environment.set("count", String(j.order.item.length));
            pm.environment.set("id", j.order.$.id);
            pm.environment.set("note", j.order.note._ + "|" + j.order.note.$.lang);
            pm.environment.set("empty", JSON.stringify(j.order.empty));
            """#, store: store, iterationCount: nil, insecure: false)
        let body = Data(#"<?xml version="1.0"?><order id="42"><item>A &lt;1&gt;</item><item>B</item><note lang="en">hi</note><empty/></order>"#.utf8)
        let tpl = (try? CurlParser.parseTemplate("curl https://x.io"))!
        let out = wait { await engine.run(.post, request: ScriptRequest(tpl), response: ScriptResponse(code: 200, headers: [], body: body, responseTime: 1), locals: [:], iteration: 0) }
        expect(out.error == nil && store.get(.environment, "first") == "A <1>" && store.get(.environment, "count") == "2" && store.get(.environment, "id") == "42"
               && store.get(.environment, "note") == "hi|en" && store.get(.environment, "empty") == "\"\"", "xml2Json in scripts: \(out.error ?? "") \(store.get(.environment, "first") ?? "-")")
    }

    static func yamlTests() {
        let y = """
        # comment
        name: "Pet \\"store\\""   # trailing comment
        version: 1.5
        count: 3
        on: true
        none: ~
        url: http://x.io/a#b
        tags: [a, "b c", {k: v}]
        list:
          - one
          - key: v1
            other: 'it''s'
          -
            - nested
        text: |
          line 1
          line 2
        folded: >-
          a
          b
        base: &base
          x: 1
        derived:
          <<: *base
          y: 2
        empty:
        "200":
          ok: yes
        """
        guard let o = (try? YAML.parse(y)) as? [String: Any] else { expect(false, "YAML parses"); return }
        expect(o["name"] as? String == "Pet \"store\"" && o["version"] as? Double == 1.5 && o["count"] as? Int == 3 && o["on"] as? Bool == true && o["none"] is NSNull,
               "YAML scalars: \(o["name"] ?? "-")")
        expect(o["url"] as? String == "http://x.io/a#b", "a # inside a value is not a comment")
        let tags = o["tags"] as? [Any]
        expect(tags?.count == 3 && tags?[1] as? String == "b c" && (tags?[2] as? [String: Any])?["k"] as? String == "v", "flow list and map")
        let list = o["list"] as? [Any]
        expect(list?.first as? String == "one" && (list?[1] as? [String: Any])?["other"] as? String == "it's" && ((list?[2] as? [Any])?.first as? String) == "nested",
               "sequences with mappings and nested lists: \(String(describing: list))")
        expect(o["text"] as? String == "line 1\nline 2\n" && o["folded"] as? String == "a b", "block scalars | and >-")
        expect((o["derived"] as? [String: Any])?["x"] as? Int == 1 && (o["derived"] as? [String: Any])?["y"] as? Int == 2, "anchors and merge keys")
        expect(o["empty"] is NSNull && (o["200"] as? [String: Any])?["ok"] as? String == "yes", "empty value; quoted keys")
    }

    static func importTests() {
        let openapi = """
        openapi: 3.0.1
        info:
          title: Petstore
        servers:
          - url: https://{env}.pets.test/v1/
            variables:
              env:
                default: api
        tags:
          - name: pets
        security:
          - bearerAuth: []
        paths:
          /pets/{petId}:
            parameters:
              - name: petId
                in: path
                required: true
                schema: {type: integer, example: 7}
            get:
              tags: [pets]
              summary: Get a pet
              parameters:
                - name: verbose
                  in: query
                  required: true
                  schema: {type: boolean}
                - name: X-Trace
                  in: header
                  schema: {type: string}
          /pets:
            post:
              tags: [pets]
              operationId: createPet
              requestBody:
                content:
                  application/json:
                    schema:
                      $ref: '#/components/schemas/Pet'
          /health:
            get:
              security: []
              summary: Health
        components:
          securitySchemes:
            bearerAuth:
              type: http
              scheme: bearer
          schemas:
            Pet:
              type: object
              properties:
                name: {type: string, example: Rex}
                tags:
                  type: array
                  items: {type: string}
        """
        guard let r = try? ForeignImport.importFile(Data(openapi.utf8)) else { expect(false, "OpenAPI YAML imports"); return }
        let c = r.collection
        expect(r.format == "OpenAPI" && c.name == "Petstore", "OpenAPI: name and format")
        expect(c.variables.first == KV("baseUrl", "https://api.pets.test/v1") || (c.variables.first?.key == "baseUrl" && c.variables.first?.value == "https://api.pets.test/v1"),
               "OpenAPI: baseUrl from servers with variables: \(c.variables.map { "\($0.key)=\($0.value)" })")
        expect(c.variables.contains { $0.key == "petId" && $0.value == "7" } && c.variables.contains { $0.key == "bearerToken" }, "OpenAPI: path parameter and token variables")
        let get = c.allRequests.first { $0.name == "Get a pet" }
        expect(get?.spec.url == "{{baseUrl}}/pets/{{petId}}?verbose=" && get?.spec.auth.type == .bearer && get?.spec.auth.token == "{{bearerToken}}"
               && get?.spec.headers.contains { $0.key == "X-Trace" && !$0.enabled } == true, "OpenAPI: URL, query, header, bearer auth: \(get?.spec.url ?? "nil")")
        let post = c.allRequests.first { $0.name == "createPet" }
        expect(post?.spec.method == "POST" && post?.spec.body.mode == .raw && post?.spec.body.raw.contains("\"name\" : \"Rex\"") == true
               && post?.spec.body.raw.contains("\"tags\"") == true, "OpenAPI: JSON body made from a $ref schema: \(post?.spec.body.raw ?? "nil")")
        expect(c.allRequests.first { $0.name == "Health" }?.spec.auth.type == AuthType.none, "OpenAPI: security: [] means no auth")
        if case .folder(let f)? = c.items.first { expect(f.name == "pets" && f.items.count == 2, "OpenAPI: tags become folders") } else { expect(false, "OpenAPI: folder") }

        let swagger = #"{"swagger":"2.0","info":{"title":"Old"},"host":"old.test","basePath":"/api","schemes":["https"],"paths":{"/login":{"post":{"summary":"Login","consumes":["application/x-www-form-urlencoded"],"parameters":[{"name":"user","in":"formData","type":"string","default":"bob"}]}},"/items":{"put":{"parameters":[{"name":"body","in":"body","schema":{"type":"object","properties":{"n":{"type":"integer"}}}}]}}},"securityDefinitions":{"key":{"type":"apiKey","name":"X-Key","in":"header"}},"security":[{"key":[]}]}"#
        let sw = try? ForeignImport.importFile(Data(swagger.utf8))
        let login = sw?.collection.allRequests.first { $0.name == "Login" }
        expect(sw?.format == "Swagger 2" && sw?.collection.variables.first?.value == "https://old.test/api" && login?.spec.body.mode == .urlencoded
               && login?.spec.body.urlencoded.first?.value == "bob" && login?.spec.auth.type == .apiKey && login?.spec.auth.apiKey == "X-Key", "Swagger 2: base URL, form body, API key")
        expect(sw?.collection.allRequests.first { $0.spec.method == "PUT" }?.spec.body.raw.contains("\"n\" : 0") == true, "Swagger 2: body parameter from schema")

        let insomnia = #"{"_type":"export","__export_format":4,"resources":[{"_id":"wrk_1","_type":"workspace","name":"Shop"},{"_id":"fld_1","_type":"request_group","parentId":"wrk_1","name":"Orders","metaSortKey":1},{"_id":"req_1","_type":"request","parentId":"fld_1","name":"List","method":"GET","url":"{{ _.base }}/orders","parameters":[{"name":"page","value":"2"}],"headers":[{"name":"X-A","value":"{{ token }}"}],"authentication":{"type":"bearer","token":"{{ _.token }}"},"metaSortKey":1},{"_id":"req_2","_type":"request","parentId":"wrk_1","name":"Create","method":"POST","url":"{{base}}/orders","body":{"mimeType":"application/json","text":"{\"a\":1}"},"metaSortKey":2},{"_id":"env_1","_type":"environment","parentId":"wrk_1","name":"Base","data":{"base":"https://shop.test"}},{"_id":"env_2","_type":"environment","parentId":"env_1","name":"Prod","data":{"token":"p"}}]}"#
        let ins = try? ForeignImport.importFile(Data(insomnia.utf8))
        let list = ins?.collection.allRequests.first { $0.name == "List" }
        expect(ins?.collection.name == "Shop" && list?.spec.url == "{{base}}/orders?page=2" && list?.spec.headers.first?.value == "{{token}}"
               && list?.spec.auth.token == "{{token}}", "Insomnia: name, URL, params, {{ _.var }} → {{var}}: \(list?.spec.url ?? "nil")")
        expect(ins?.collection.variables.first == KV("base", "https://shop.test") || ins?.collection.variables.first?.value == "https://shop.test", "Insomnia: base environment → collection variables")
        expect(ins?.environments.first?.name == "Prod" && ins?.environments.first?.values.first?.value == "p", "Insomnia: sub-environments")
        expect(ins?.collection.allRequests.first { $0.name == "Create" }?.spec.body.language == .json, "Insomnia: JSON body")

        let ins5 = """
        type: collection.insomnia.rest/5.0
        name: Five
        collection:
          - name: Users
            children:
              - url: "{{ _.base }}/users"
                name: All users
                method: GET
        environments:
          name: Base Environment
          data:
            base: https://five.test
        """
        let r5 = try? ForeignImport.importFile(Data(ins5.utf8))
        expect(r5?.collection.name == "Five" && r5?.collection.allRequests.first?.spec.url == "{{base}}/users" && r5?.collection.variables.first?.value == "https://five.test",
               "Insomnia v5 YAML")

        let har = #"{"log":{"version":"1.2","entries":[{"request":{"method":"POST","url":"https://h.test/api/v1/send?x=1","headers":[{"name":":authority","value":"h.test"},{"name":"Content-Type","value":"application/json"},{"name":"Accept-Encoding","value":"gzip"}],"postData":{"mimeType":"application/json","text":"{\"m\":1}"}}}]}}"#
        let h = try? ForeignImport.importFile(Data(har.utf8))
        let hr = h?.collection.allRequests.first
        expect(h?.format == "HAR" && hr?.name == "POST /api/v1/send" && hr?.spec.headers.map(\.key) == ["Content-Type"] && hr?.spec.body.raw == "{\"m\":1}", "HAR import")
        expect((try? ForeignImport.importFile(Data(#"{"hello":1}"#.utf8))) == nil, "other JSON is not taken for an import")
        // Found by hand: an example inside `schema` was dropped, and type names came in as values ("string").
        let schemaEx = """
        openapi: 3.0.3
        info: {title: S}
        servers: [{url: "http://h.test"}]
        paths:
          /o/{id}:
            get:
              parameters:
                - {name: id, in: path, required: true, schema: {type: string}}
                - {name: limit, in: query, schema: {type: integer, example: 20}}
                - {name: sort, in: query, schema: {type: string, enum: [asc, desc]}}
                - {name: page, in: query, schema: {type: integer}}
                - {name: X-Trace, in: header, schema: {type: string}}
        """
        if let sc = try? ForeignImport.importFile(Data(schemaEx.utf8))?.collection, let rq = sc.allRequests.first {
            expect(rq.spec.url == "{{baseUrl}}/o/{{id}}?limit=20&sort=asc", "OpenAPI: schema example and enum become query values: \(rq.spec.url)")
            expect(sc.variables.first { $0.key == "id" }?.value == "" && rq.spec.headers.first?.value == "", "OpenAPI: no \"string\" placeholder values")
        } else { expect(false, "OpenAPI with schema examples imports") }
        do { _ = try ForeignImport.importFile(Data(#"{"openapi":"3.0.0","info":{"title":"E"},"paths":{}}"#.utf8)); expect(false, "empty OpenAPI") }
        catch { expect(error.localizedDescription.contains("no requests"), "an empty spec says so") }
    }
}
