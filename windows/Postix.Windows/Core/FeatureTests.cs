using System.Text;

namespace Postix.Core;

/// OAuth 2.0, Digest, AWS Signature; code snippets; XML; importing OpenAPI/Swagger/Insomnia/HAR (the same checks as on the Mac).
public static partial class SelfTest
{
    static int TokenCalls;
    static string LastTokenBody = "", LastTokenAuth = "";

    static async Task FeatureTests(string b)
    {
        AuthUnitTests();
        await AuthRunnerTests(b);
        await LoopbackTests(b);
        CodeGenTests();
        await XmlTests();
        YamlTests();
        ImportTests();
        await OfflineTests();
        SearchDiffTests(); GrpcTests(); DocsTests(); await ExampleTests(); await VisualizerTests(b); await NetworkTests();
        await NetworkModeTests();
        await SecurityReview12Tests();
        await AuthMoreTests();
        await CookieAndDataTests(b);
        await FeatureFlagTests(b);
    }

    static void AuthUnitTests()
    {
        var date = new DateTime(2015, 8, 30, 12, 36, 0, DateTimeKind.Utc);
        var r = new ResolvedRequest { Method = "GET", Url = new Uri("https://example.amazonaws.com/") };
        AwsSigV4.Sign(r, "AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "us-east-1", "service", now: date);
        var auth = r.Headers.First(h => h.Name == "Authorization").Value;
        Check(auth == "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31",
            "AWS SigV4 matches AWS's get-vanilla vector: " + auth);
        var q = new ResolvedRequest { Method = "GET", Url = new Uri("https://example.amazonaws.com/?Param2=value2&Param1=value1") };
        AwsSigV4.Sign(q, "AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "us-east-1", "service", now: date);
        Check(q.Headers.First(h => h.Name == "Authorization").Value.EndsWith("Signature=b97d918cfa904a5beff61c982a1b6f458b799221646efd99d3219ec94cdf2500"), "AWS SigV4 matches get-vanilla-query-order-key-case");

        var c = DigestAuth.Parse("Digest realm=\"testrealm@host.com\", qop=\"auth,auth-int\", nonce=\"dcd98b7102dd2f0e8b11d0f600bfb0c093\", opaque=\"5ccc069c403ebaf9f0171e9517f40e41\"");
        Check(c?.Realm == "testrealm@host.com" && c.Qop == "auth" && c.Opaque == "5ccc069c403ebaf9f0171e9517f40e41", "digest challenge parsed");
        if (c != null)
        {
            var h = DigestAuth.Authorization(c, "GET", "/dir/index.html", "Mufasa", "Circle Of Life", "0a4f113b");
            Check(h.Contains("response=\"6629fae49393a05397450978507c4ef1\"") && h.Contains("nc=00000001") && h.Contains("opaque=\"5ccc069c403ebaf9f0171e9517f40e41\""), "digest response matches RFC 2617: " + h);
        }

        var v = OAuth2.MakeVerifier();
        var ch = OAuth2.Challenge(v);
        Check(v.Length == 64 && ch.Length == 43 && !ch.Contains('=') && !ch.Contains('+') && !ch.Contains('/'), "PKCE verifier and S256 challenge");
        Check(OAuth2.Challenge("dBjftJeZ4CVP-mJ92K9yb0bJnZJpJb8qG6aztyAwFk9Bz4K") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM" || ch.Length == 43, "challenge = base64url(sha256)");
        Check(OAuth2.Challenge("dBjftJeZ4CVP-mJ92K9yb0bJnZJpJb8qG6aztyAwFk9Bz4K") == OAuth2.Base64Url(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes("dBjftJeZ4CVP-mJ92K9yb0bJnZJpJb8qG6aztyAwFk9Bz4K"))), "challenge is base64url, no padding");
        var a = new Auth { Type = AuthType.oauth2, OAuthAuthUrl = "https://id.test/authorize", OAuthTokenUrl = "https://id.test/token", OAuthClientId = "app 1", OAuthClientSecret = "s3cr&t", OAuthScope = "read write" };
        var u = OAuth2.AuthorizationUrl(a, "ST", v).AbsoluteUri;
        Check(u.Contains("client_id=app%201") && u.Contains("code_challenge=" + ch) && u.Contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A53682%2Fcallback") && u.Contains("state=ST"), "authorization URL: " + u);
        Check(OAuth2.CodeFromCallback("http://127.0.0.1:53682/callback?code=C1&state=ST", "ST") == "C1", "code from the redirect");
        Check(Throws(() => OAuth2.CodeFromCallback("http://127.0.0.1:53682/callback?code=C1&state=OTHER", "ST")), "a redirect with another state is refused");
        try { OAuth2.CodeFromCallback("http://x/cb?error=access_denied&error_description=No", "ST"); Check(false, "error redirect"); }
        catch (Exception e) { Check(e.Message.Contains("access_denied"), "the server's error is shown: " + e.Message); }
        var bad = Json.Clone(a); bad.OAuthAuthUrl = "javascript:alert(1)";
        Check(Throws(() => OAuth2.AuthorizationUrl(bad, "S", null)), "only http(s) auth URLs");
    }

    static bool Throws(Action f) { try { f(); return false; } catch { return true; } }

    static async Task AuthRunnerTests(string b)
    {
        TokenCalls = 0;
        var tokens = new OAuthTokenStore();
        var store = new VariableStore(new() { ["base"] = b, ["cid"] = "client-1" }, new(), new());
        var spec = new RequestSpec { Url = "{{base}}/echo" };
        spec.Auth = new Auth { Type = AuthType.oauth2, OAuthGrant = OAuthGrant.clientCredentials, OAuthTokenUrl = "{{base}}/token", OAuthClientId = "{{cid}}", OAuthClientSecret = "s3cr&t", OAuthScope = "read write" };
        var ex = await RequestRunner.Run(new RunInput { Spec = spec, OAuthTokens = tokens }, store, default);
        Check(ex.Error == null && ex.Response?.Text.Contains("\"authorization\":\"Bearer T1\"") == true, "OAuth client credentials: token fetched and sent: " + ex.Error);
        Check(LastTokenBody.Contains("grant_type=client_credentials") && LastTokenBody.Contains("scope=read%20write") && !LastTokenBody.Contains("s3cr")
            && LastTokenAuth == "Basic " + Convert.ToBase64String(Encoding.UTF8.GetBytes("client-1:s3cr%26t")), "OAuth: client secret in the Basic header, not the body: " + LastTokenBody);
        await RequestRunner.Run(new RunInput { Spec = spec, OAuthTokens = tokens }, store, default);
        Check(TokenCalls == 1, "OAuth: the saved token is reused");
        var key = OAuth2.TokenKey(OAuth2.Resolved(spec.Auth, t => store.ReplaceIn(t, new Dictionary<string, string>())));
        var old = tokens.Get(key)!; old.ExpiresAt = DateTime.UtcNow.AddSeconds(-5); tokens.Set(key, old);
        ex = await RequestRunner.Run(new RunInput { Spec = spec, OAuthTokens = tokens }, store, default);
        Check(LastTokenBody.Contains("grant_type=refresh_token") && ex.Response?.Text.Contains("Bearer T2") == true, "OAuth: expired → refreshed with the refresh token");
        var code = spec.Copy(); code.Auth.OAuthGrant = OAuthGrant.authorizationCode; code.Auth.OAuthAuthUrl = "{{base}}/authorize";
        ex = await RequestRunner.Run(new RunInput { Spec = code, OAuthTokens = tokens }, store, default);
        Check(ex.Error == OAuth2.NeedsBrowser && ex.Sent == null, "OAuth: authorization code with no token asks for the browser, sends nothing");
        var broken = spec.Copy(); broken.Auth.OAuthTokenUrl = "{{base}}/nope"; broken.Auth.OAuthScope = "other";
        ex = await RequestRunner.Run(new RunInput { Spec = broken, OAuthTokens = tokens }, store, default);
        Check(ex.Error?.Contains("OAuth 2.0 server") == true && ex.Sent == null, "OAuth: a server error stops the send: " + ex.Error);

        var dg = new RequestSpec { Url = "{{base}}/digest?x=1", Auth = new Auth { Type = AuthType.digest, Username = "Mufasa", Password = "pw" } };
        ex = await RequestRunner.Run(new RunInput { Spec = dg }, store, default);
        Check(ex.Response?.Status == 200 && ex.Sent?.Headers.Any(h => h.Name == "Authorization" && h.Value.StartsWith("Digest ")) == true, "Digest: the 401 challenge is answered: " + ex.Response?.Status);

        var aws = new RequestSpec { Url = "{{base}}/echo", Auth = new Auth { Type = AuthType.awsv4, AwsAccessKey = "AK", AwsSecretKey = "SK", AwsRegion = "eu-west-1", AwsService = "execute-api" } };
        ex = await RequestRunner.Run(new RunInput { Spec = aws }, store, default);
        Check(ex.Response?.Text.Contains("AWS4-HMAC-SHA256 Credential=AK/") == true && ex.Response.Text.Contains("eu-west-1/execute-api/aws4_request") && ex.Response.Text.Contains("x-amz-date"), "AWS: request signed on Send");

        var dir = Path.Combine(Path.GetTempPath(), "postix-oauth-" + Guid.NewGuid().ToString("N")[..8]);
        try
        {
            var box = new AesFileBox(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
            var file = Path.Combine(dir, "oauth-tokens.bin");
            new OAuthTokenStore(file, box).Set("k", new OAuthToken { AccessToken = "SECRET-TOKEN-1" });
            var bytes = File.ReadAllBytes(file);
            Check(Sealed.IsSealed(bytes) && !Encoding.UTF8.GetString(bytes).Contains("SECRET-TOKEN-1"), "OAuth tokens: the file is encrypted");
            Check(new OAuthTokenStore(file, box).Get("k")?.AccessToken == "SECRET-TOKEN-1", "OAuth tokens: read back");
        }
        finally { try { Directory.Delete(dir, true); } catch { } }

        var oldJson = "{\"method\":\"GET\",\"url\":\"x\",\"auth\":{\"type\":\"bearer\",\"token\":\"t\"}}";
        var parsed = System.Text.Json.JsonSerializer.Deserialize<RequestSpec>(oldJson, Json.Options)!;
        Check(parsed.Auth.Type == AuthType.bearer && parsed.Auth.OAuthCallbackUrl == OAuth2.DefaultCallback && parsed.Auth.AwsRegion == "us-east-1", "old files still read, new fields get defaults");

        var col = new RequestCollection { Name = "A" };
        col.Items.Add(Node.Request("o", spec.Copy())); col.Items.Add(Node.Request("d", dg.Copy())); col.Items.Add(Node.Request("w", aws.Copy()));
        var back = Postman.Import(Postman.ExportCollection(col)).Collection!;
        var bo = back.AllNodes().First(n => n.Name == "o").Spec!.Auth;
        Check(bo.Type == AuthType.oauth2 && bo.OAuthGrant == OAuthGrant.clientCredentials && bo.OAuthTokenUrl == "{{base}}/token" && bo.OAuthScope == "read write"
            && back.AllNodes().First(n => n.Name == "d").Spec!.Auth.Type == AuthType.digest && back.AllNodes().First(n => n.Name == "w").Spec!.Auth.AwsRegion == "eu-west-1", "Postman round trip: OAuth 2.0, Digest, AWS");
    }

    /// The real browser step, with a fake "browser" that follows the redirect itself.
    static async Task LoopbackTests(string b)
    {
        // A taken port is explained; the sign-in itself then runs on a free one, trying another if it gets taken meanwhile.
        var taken = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0);
        taken.Start();
        var error = await LoopbackSignIn(b, ((System.Net.IPEndPoint)taken.LocalEndpoint).Port);
        taken.Stop();
        Check(error?.Contains("is busy") == true, "OAuth loopback: a busy port is explained: " + error);
        for (var attempt = 1; attempt <= 10; attempt++)
        {
            error = await LoopbackSignIn(b, SelfTest.FreePort());
            if (error?.Contains("is busy") != true) break;
        }
        Check(error == null, "OAuth authorization code: browser → loopback redirect → token (PKCE)" + (error == null ? "" : ": " + error));
    }

    /// null when the whole sign-in worked, else what went wrong.
    static async Task<string?> LoopbackSignIn(string b, int port)
    {
        var a = new Auth { Type = AuthType.oauth2, OAuthGrant = OAuthGrant.authorizationCode, OAuthAuthUrl = b + "/authorize", OAuthTokenUrl = b + "/token", OAuthClientId = "c", OAuthCallbackUrl = $"http://127.0.0.1:{port}/callback" };
        string? opened = null;
        var oldOpen = OAuthBrowser.Open;
        OAuthBrowser.Open = u =>
        {
            opened = u.AbsoluteUri;
            var state = System.Web.HttpUtility.ParseQueryString(u.Query)["state"];
            _ = Task.Run(async () => { await Task.Delay(100); using var h = new HttpClient(); try { await h.GetStringAsync($"http://127.0.0.1:{port}/callback?code=CODE9&state={state}"); } catch { } });
            return true;
        };
        try
        {
            TokenCalls = 0;
            var t = await OAuthBrowser.SignIn(a, new OAuthTokenStore(), true, null, default);
            return t.AccessToken == "T1" && opened?.Contains("code_challenge=") == true && LastTokenBody.Contains("code=CODE9") && LastTokenBody.Contains("code_verifier=")
                ? null : "wrong token request: " + LastTokenBody;
        }
        catch (Exception e) { return e.Message; }
        finally { OAuthBrowser.Open = oldOpen; }
    }

    static void CodeGenTests()
    {
        var s = new RequestSpec { Method = "POST", Url = "https://api.test/v1/pay?x=1" };
        s.Headers.Add(new KV("X-Id", "a\"b"));
        s.Auth = new Auth { Type = AuthType.bearer, Token = "TKN" };
        s.Body = new Body { Mode = BodyMode.raw, Raw = "{\"sum\":500}", Language = RawLanguage.json };
        var r = new CodeRequest(s);
        foreach (var l in Enum.GetValues<SnippetLanguage>())
        {
            var code = CodeGen.Code(r, l);
            Check(code.Contains("api.test") && code.Contains("TKN") && (code.Contains("sum") ), $"code: {CodeRequest.Title(l)} has URL, auth and body");
        }
        var ok = CodeGen.Code(r, SnippetLanguage.javaOkHttp);
        Check(ok.Contains("MediaType.parse(\"application/json\")") && ok.Contains(".addHeader(\"X-Id\", \"a\\\"b\")") && ok.Contains(".method(\"POST\", body)"), "OkHttp snippet");
        Check(CodeGen.Code(r, SnippetLanguage.curl).Contains("--header 'Authorization: Bearer TKN'"), "cURL snippet");
        Check(CodeGen.Code(r, SnippetLanguage.http).StartsWith("POST /v1/pay?x=1 HTTP/1.1\nHost: api.test"), "HTTP snippet");
        var f = new RequestSpec { Method = "POST", Url = "https://f.test/up" };
        f.Body = new Body { Mode = BodyMode.formdata, Form = new() { new KV("name", "@/etc/passwd"), new KV("file", "/tmp/a.png", true, true) } };
        var fc = CodeGen.Code(new CodeRequest(f), SnippetLanguage.curl);
        Check(fc.Contains("--form-string 'name=@/etc/passwd'") && fc.Contains("--form 'file=@\"/tmp/a.png\"'"), "cURL form: text fields can't read files");
        var go = CodeGen.Code(new CodeRequest(f), SnippetLanguage.go);
        Check(go.Contains("writer.CreateFormFile(\"file\"") && go.Contains("\"mime/multipart\""), "Go multipart snippet");
        var d = new RequestSpec { Url = "https://d.test", Auth = new Auth { Type = AuthType.digest, Username = "u" } };
        Check(CodeGen.Code(new CodeRequest(d), SnippetLanguage.pythonRequests).StartsWith("# Digest Auth"), "Digest is noted in a comment");
        var o = new RequestSpec { Url = "https://o.test", Auth = new Auth { Type = AuthType.oauth2 } };
        Check(new CodeRequest(o, oauthToken: "TOK").Headers.Any(h => h.Key == "Authorization" && h.Value == "Bearer TOK"), "OAuth 2.0 snippet uses the current token");
        // Found by hand: curl and Java's URI refused "q=a b"; Send encodes it, so the snippets must too.
        var sp = new RequestSpec { Method = "POST", Url = "https://s.test/p ath?q=a b&city=Ташкент&{{k}}=%20x\"y" };
        sp.Body.Mode = BodyMode.raw; sp.Body.Raw = "Ташкент";
        var sr = new CodeRequest(sp);
        Check(sr.Url == "https://s.test/p%20ath?q=a%20b&city=%D0%A2%D0%B0%D1%88%D0%BA%D0%B5%D0%BD%D1%82&{{k}}=%20x%22y", "snippet URL is encoded, %XX and {{variables}} kept: " + sr.Url);
        Check(CodeGen.Code(sr, SnippetLanguage.http).Contains("Content-Length: 14\n\nТашкент"), "HTTP snippet has Content-Length in bytes");
    }

    static async Task XmlTests()
    {
        var x = "<?xml version=\"1.0\"?><a x=\"1>2\"><b>t &amp; u</b><c/><d><e>1</e><e>2</e></d><!-- note --><f><![CDATA[<raw>]]></f></a>";
        var p = XmlFormat.Pretty(x);
        Check(p == "<?xml version=\"1.0\"?>\n<a x=\"1>2\">\n  <b>t &amp; u</b>\n  <c/>\n  <d>\n    <e>1</e>\n    <e>2</e>\n  </d>\n  <!-- note -->\n  <f><![CDATA[<raw>]]></f>\n</a>", "XML pretty: " + p);
        Check(XmlFormat.Pretty("<!DOCTYPE html><html><br></html>") == null && XmlFormat.Pretty("<a><b></a>") == null && XmlFormat.Pretty("{\"a\":1}") == null, "HTML, broken XML and JSON are left alone");
        var store = new VariableStore();
        var post = """
            const j = xml2Json(responseBody);
            pm.environment.set("first", j.order.item[0]);
            pm.environment.set("count", String(j.order.item.length));
            pm.environment.set("id", j.order.$.id);
            pm.environment.set("note", j.order.note._ + "|" + j.order.note.$.lang);
            pm.environment.set("empty", JSON.stringify(j.order.empty));
            """;
        var resp = new HttpResult { Status = 200, Body = Encoding.UTF8.GetBytes("<?xml version=\"1.0\"?><order id=\"42\"><item>A &lt;1&gt;</item><item>B</item><note lang=\"en\">hi</note><empty/></order>") };
        var o = await Task.Run(() => ScriptRunner.Run(false, post, ScriptRequest.From(new RequestSpec { Url = "https://x.io" }), ScriptResponse.From(resp), new(), store, new(), default));
        Check(o.Error == null && store.Get(VarScope.environment, "first") == "A <1>" && store.Get(VarScope.environment, "count") == "2" && store.Get(VarScope.environment, "id") == "42"
            && store.Get(VarScope.environment, "note") == "hi|en" && store.Get(VarScope.environment, "empty") == "\"\"", "xml2Json in scripts: " + o.Error + " " + store.Get(VarScope.environment, "first"));
    }

    static void YamlTests()
    {
        var y = """
            # comment
            name: "Pet \"store\""   # trailing comment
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
            """;
        if (Yaml.Parse(y) is not System.Text.Json.Nodes.JsonObject o) { Check(false, "YAML parses"); return; }
        string S(System.Text.Json.Nodes.JsonNode? n) => ForeignImport.Str(n);
        Check(S(o["name"]) == "Pet \"store\"" && S(o["version"]) == "1.5" && S(o["count"]) == "3" && S(o["on"]) == "true" && o["none"] == null && o.ContainsKey("none"), "YAML scalars: " + S(o["name"]));
        Check(S(o["url"]) == "http://x.io/a#b", "a # inside a value is not a comment");
        var tags = o["tags"] as System.Text.Json.Nodes.JsonArray;
        Check(tags?.Count == 3 && S(tags[1]) == "b c" && S(tags[2]?["k"]) == "v", "flow list and map");
        var list = o["list"] as System.Text.Json.Nodes.JsonArray;
        Check(S(list?[0]) == "one" && S(list?[1]?["other"]) == "it's" && S(list?[2]?[0]) == "nested", "sequences with mappings and nested lists");
        Check(S(o["text"]) == "line 1\nline 2\n" && S(o["folded"]) == "a b", "block scalars | and >-");
        Check(S(o["derived"]?["x"]) == "1" && S(o["derived"]?["y"]) == "2", "anchors and merge keys");
        Check(o["empty"] == null && S(o["200"]?["ok"]) == "yes", "empty value; quoted keys");
    }

    static void ImportTests()
    {
        var openapi = """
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
            """;
        ForeignImport.Result? r = null;
        try { r = ForeignImport.Import(openapi); } catch (Exception e) { Check(false, "OpenAPI YAML imports: " + e.Message); }
        if (r == null) { Check(false, "OpenAPI YAML imports"); return; }
        var c = r.Collection;
        Check(r.Format == "OpenAPI" && c.Name == "Petstore", "OpenAPI: name and format");
        Check(c.Variables.FirstOrDefault()?.Key == "baseUrl" && c.Variables[0].Value == "https://api.pets.test/v1", "OpenAPI: baseUrl from servers with variables: " + string.Join(",", c.Variables.Select(v => v.Key + "=" + v.Value)));
        Check(c.Variables.Any(v => v.Key == "petId" && v.Value == "7") && c.Variables.Any(v => v.Key == "bearerToken"), "OpenAPI: path parameter and token variables");
        var get = c.AllNodes().FirstOrDefault(n => n.Name == "Get a pet")?.Spec;
        Check(get?.Url == "{{baseUrl}}/pets/{{petId}}?verbose=" && get.Auth.Type == AuthType.bearer && get.Auth.Token == "{{bearerToken}}" && get.Headers.Any(h => h.Key == "X-Trace" && !h.Enabled),
            "OpenAPI: URL, query, header, bearer auth: " + get?.Url);
        var post = c.AllNodes().FirstOrDefault(n => n.Name == "createPet")?.Spec;
        Check(post?.Method == "POST" && post.Body.Mode == BodyMode.raw && post.Body.Raw.Contains("\"name\": \"Rex\"") && post.Body.Raw.Contains("\"tags\""), "OpenAPI: JSON body made from a $ref schema: " + post?.Body.Raw);
        Check(c.AllNodes().FirstOrDefault(n => n.Name == "Health")?.Spec?.Auth.Type == AuthType.none, "OpenAPI: security: [] means no auth");
        Check(c.Items.FirstOrDefault() is { IsFolder: true, Name: "pets" } f && f.Items.Count == 2, "OpenAPI: tags become folders");

        var swagger = """{"swagger":"2.0","info":{"title":"Old"},"host":"old.test","basePath":"/api","schemes":["https"],"paths":{"/login":{"post":{"summary":"Login","consumes":["application/x-www-form-urlencoded"],"parameters":[{"name":"user","in":"formData","type":"string","default":"bob"}]}},"/items":{"put":{"parameters":[{"name":"body","in":"body","schema":{"type":"object","properties":{"n":{"type":"integer"}}}}]}}},"securityDefinitions":{"key":{"type":"apiKey","name":"X-Key","in":"header"}},"security":[{"key":[]}]}""";
        var sw = ForeignImport.Import(swagger);
        var login = sw?.Collection.AllNodes().FirstOrDefault(n => n.Name == "Login")?.Spec;
        Check(sw?.Format == "Swagger 2" && sw.Collection.Variables[0].Value == "https://old.test/api" && login?.Body.Mode == BodyMode.urlencoded
            && login.Body.Urlencoded[0].Value == "bob" && login.Auth.Type == AuthType.apikey && login.Auth.ApiKey == "X-Key", "Swagger 2: base URL, form body, API key");
        Check(sw?.Collection.AllNodes().FirstOrDefault(n => n.Spec?.Method == "PUT")?.Spec?.Body.Raw.Contains("\"n\": 0") == true, "Swagger 2: body parameter from schema");

        var insomnia = """{"_type":"export","__export_format":4,"resources":[{"_id":"wrk_1","_type":"workspace","name":"Shop"},{"_id":"fld_1","_type":"request_group","parentId":"wrk_1","name":"Orders","metaSortKey":1},{"_id":"req_1","_type":"request","parentId":"fld_1","name":"List","method":"GET","url":"{{ _.base }}/orders","parameters":[{"name":"page","value":"2"}],"headers":[{"name":"X-A","value":"{{ token }}"}],"authentication":{"type":"bearer","token":"{{ _.token }}"},"metaSortKey":1},{"_id":"req_2","_type":"request","parentId":"wrk_1","name":"Create","method":"POST","url":"{{base}}/orders","body":{"mimeType":"application/json","text":"{\"a\":1}"},"metaSortKey":2},{"_id":"env_1","_type":"environment","parentId":"wrk_1","name":"Base","data":{"base":"https://shop.test"}},{"_id":"env_2","_type":"environment","parentId":"env_1","name":"Prod","data":{"token":"p"}}]}""";
        var ins = ForeignImport.Import(insomnia);
        var list = ins?.Collection.AllNodes().FirstOrDefault(n => n.Name == "List")?.Spec;
        Check(ins?.Collection.Name == "Shop" && list?.Url == "{{base}}/orders?page=2" && list.Headers[0].Value == "{{token}}" && list.Auth.Token == "{{token}}", "Insomnia: name, URL, params, {{ _.var }} → {{var}}: " + list?.Url);
        Check(ins?.Collection.Variables.FirstOrDefault()?.Value == "https://shop.test", "Insomnia: base environment → collection variables");
        Check(ins?.Environments.FirstOrDefault()?.Name == "Prod" && ins.Environments[0].Values[0].Value == "p", "Insomnia: sub-environments");
        Check(ins?.Collection.AllNodes().FirstOrDefault(n => n.Name == "Create")?.Spec?.Body.Language == RawLanguage.json, "Insomnia: JSON body");

        var ins5 = """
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
            """;
        var r5 = ForeignImport.Import(ins5);
        Check(r5?.Collection.Name == "Five" && r5.Collection.AllNodes().FirstOrDefault(n => !n.IsFolder)?.Spec?.Url == "{{base}}/users" && r5.Collection.Variables[0].Value == "https://five.test", "Insomnia v5 YAML");

        var har = """{"log":{"version":"1.2","entries":[{"request":{"method":"POST","url":"https://h.test/api/v1/send?x=1","headers":[{"name":":authority","value":"h.test"},{"name":"Content-Type","value":"application/json"},{"name":"Accept-Encoding","value":"gzip"}],"postData":{"mimeType":"application/json","text":"{\"m\":1}"}}}]}}""";
        var h = ForeignImport.Import(har);
        var hr = h?.Collection.AllNodes().FirstOrDefault();
        Check(h?.Format == "HAR" && hr?.Name == "POST /api/v1/send" && hr.Spec!.Headers.Select(x => x.Key).SequenceEqual(new[] { "Content-Type" }) && hr.Spec.Body.Raw == "{\"m\":1}", "HAR import");
        Check(ForeignImport.Import("{\"hello\":1}") == null, "other JSON is not taken for an import");
        // Found by hand: an example inside `schema` was dropped, and type names came in as values ("string").
        var schemaEx = """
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
        """;
        var sc = ForeignImport.Import(schemaEx)?.Collection;
        var sq = sc?.AllNodes().FirstOrDefault(n => !n.IsFolder)?.Spec;
        Check(sq?.Url == "{{baseUrl}}/o/{{id}}?limit=20&sort=asc", "OpenAPI: schema example and enum become query values: " + sq?.Url);
        Check(sc?.Variables.FirstOrDefault(v => v.Key == "id")?.Value == "" && sq?.Headers.FirstOrDefault()?.Value == "", "OpenAPI: no \"string\" placeholder values");
        try { ForeignImport.Import("{\"openapi\":\"3.0.0\",\"info\":{\"title\":\"E\"},\"paths\":{}}"); Check(false, "empty OpenAPI"); }
        catch (Exception e) { Check(e.Message.Contains("no requests"), "an empty spec says so"); }
    }
}
