using System.Net;
using System.Text;

namespace Postix.Core;

/// `Postix --selftest`: the core against a local test server (curl, variables, scripts, security, storage).
public static partial class SelfTest
{
    static int failures;
    static readonly List<string> failed = new();
    static void Check(bool ok, string what)
    {
        Console.WriteLine(ok ? $"✓ {what}" : $"✗ {what}");
        if (!ok) { failures++; lock (failed) failed.Add(what); }
    }

    /// A port the system says is free right now. Guessing a number hits ports that are taken or, on Windows, reserved.
    internal static int FreePort()
    {
        var l = new System.Net.Sockets.TcpListener(IPAddress.Loopback, 0);
        l.Start();
        try { return ((IPEndPoint)l.LocalEndpoint).Port; } finally { l.Stop(); }
    }

    /// The test server; another free port if someone took this one in between.
    static (HttpListener, int) StartServer()
    {
        for (var attempt = 1; ; attempt++)
        {
            var port = FreePort();
            var server = new HttpListener();
            server.Prefixes.Add($"http://127.0.0.1:{port}/");
            server.Prefixes.Add($"http://localhost:{port}/");
            try { server.Start(); return (server, port); }
            catch (HttpListenerException) when (attempt < 10) { }
        }
    }

    public static async Task<int> Run()
    {
        failures = 0;
        var (server, port) = StartServer();
        var serving = Task.Run(() => Serve(server, port));
        var b = $"http://127.0.0.1:{port}";

        CurlTests();
        VariableTests();
        await HttpTests(b);
        await ScriptTests(b);
        StorageTests();
        PostmanTests();
        BugReportTests();
        VariableNameTests();
        await FeatureTests(b);

        server.Stop();
        foreach (var f in failed) Console.WriteLine("FAILED: " + f);   // plain ASCII marker, readable in any CI log
        Console.WriteLine(failures == 0 ? "selftest: OK" : $"selftest: {failures} failed");
        return failures == 0 ? 0 : 1;
    }

    static async Task Serve(HttpListener server, int port)
    {
        while (server.IsListening)
        {
            HttpListenerContext ctx;
            try { ctx = await server.GetContextAsync(); } catch { return; }
            _ = Task.Run(async () =>
            {
                var req = ctx.Request; var res = ctx.Response;
                var path = req.Url!.AbsolutePath;
                string body = new StreamReader(req.InputStream).ReadToEnd();
                byte[] Out(string s) => Encoding.UTF8.GetBytes(s);
                try
                {
                    switch (path)
                    {
                        case "/echo":
                            res.ContentType = "application/json";
                            var headers = string.Join(",", req.Headers.AllKeys.Select(k => System.Text.Json.JsonSerializer.Serialize(k!.ToLowerInvariant()) + ":" + System.Text.Json.JsonSerializer.Serialize(req.Headers[k])));
                            var o = Out($"{{\"method\":\"{req.HttpMethod}\",\"query\":{System.Text.Json.JsonSerializer.Serialize(req.Url.Query)},\"body\":{System.Text.Json.JsonSerializer.Serialize(body)},\"headers\":{{{headers}}}}}");
                            await res.OutputStream.WriteAsync(o); break;
                        case "/setcookie": res.Headers.Add("Set-Cookie", "sid=s1; Path=/"); await res.OutputStream.WriteAsync(Out("ok")); break;
                        case "/redirect-same": res.StatusCode = 302; res.RedirectLocation = $"http://127.0.0.1:{port}/echo"; break;
                        case "/redirect-other": res.StatusCode = 302; res.RedirectLocation = $"http://localhost:{port}/echo"; break;
                        case "/big":
                            res.SendChunked = true;
                            var chunk = new byte[1 << 20];
                            for (int i = 0; i < 40; i++) await res.OutputStream.WriteAsync(chunk);
                            break;
                        case "/token":
                            Interlocked.Increment(ref TokenCalls);
                            LastTokenBody = body; LastTokenAuth = req.Headers["Authorization"] ?? "";
                            res.ContentType = "application/json";
                            await res.OutputStream.WriteAsync(Out(body.Contains("refresh_token=R1") ? "{\"access_token\":\"T2\",\"expires_in\":3600}"
                                : $"{{\"access_token\":\"T{TokenCalls}\",\"expires_in\":3600,\"refresh_token\":\"R1\",\"token_type\":\"Bearer\"}}")); break;
                        case "/digest":
                            var h = req.Headers["Authorization"];
                            if (h != null && h.StartsWith("Digest ")) res.StatusCode = h.Contains("username=\"Mufasa\"") && h.Contains("uri=\"/digest?x=1\"") ? 200 : 403;
                            else { res.StatusCode = 401; res.AddHeader("WWW-Authenticate", "Digest realm=\"r\", qop=\"auth\", nonce=\"N1\", algorithm=MD5"); }
                            break;
                        case "/slow": await Task.Delay(1500); await res.OutputStream.WriteAsync(Out("slow")); break;
                        default: res.StatusCode = 404; await res.OutputStream.WriteAsync(Out("nope")); break;
                    }
                }
                catch { }
                try { res.Close(); } catch { }
            });
        }
    }

    static void CurlTests()
    {
        var p = Curl.Parse("curl 'https://x.io/a?b=1' -H 'Content-Type: application/json' -H 'X-A: 1' --data-raw '{\"a\":1}'");
        Check(p.Spec.Method == "POST" && p.Spec.Url == "https://x.io/a?b=1" && p.Spec.Body.Mode == BodyMode.raw, "curl: method, url, body");
        Check(p.Spec.Body.Raw == "{\n  \"a\": 1\n}", "curl: JSON body beautified");
        Check(p.Spec.Headers.Count == 2 && !p.Spec.Settings.FollowRedirects, "curl: headers, no -L means no redirects");
        var multi = Curl.Parse("curl -i \\\n\t-X POST \\\n\t-H \"Authorization: Bearer abc\" \\\n\t-H \"content-length: 9\" \\\n\t-d \"{\\\"x\\\":1}\" \\\n\t\"https://api.test/t\"\n");
        Check(multi.Spec.Headers.Count == 2 && !multi.Spec.Headers[1].Enabled && multi.Spec.Url == "https://api.test/t", "curl: multi-line paste, content-length kept off");
        var cmd = Curl.Parse("curl ^\"https://x.io/c^\" ^\n  -H ^\"accept: */*^\" ^\n  --data-raw ^\"^{^\\^\"k^\\^\":1^}^\"");
        Check(cmd.Spec.Url == "https://x.io/c" && cmd.Spec.Headers[0].Value == "*/*" && cmd.Spec.Body.Raw.Contains("\"k\""), "curl: Windows cmd format");
        var file = Curl.Parse("curl https://x.io -d @/etc/passwd -F 'a=@/tmp/f.bin' ");
        Check(file.Spec.Body.Mode == BodyMode.formdata && file.Spec.Body.Form[0].IsFile, "curl: @file becomes a file row, not read");
        var form = Curl.Parse("curl https://x.io -d 'a=1&b=two%20words'");
        Check(form.Spec.Body.Mode == BodyMode.urlencoded && form.Spec.Body.Urlencoded[1].Value == "two words", "curl: a=1&b=2 is urlencoded");
        var s = new RequestSpec { Url = "-o/tmp/x", Method = "GET;touch /tmp/p" };
        s.Body.Mode = BodyMode.formdata; s.Body.Form = new() { new("a", "@/etc/passwd"), new("f", "/tmp/up.bin", isFile: true) };
        var exp = Curl.Export(s);
        Check(exp.StartsWith("curl --url '-o/tmp/x'") && exp.Contains("-X 'GET;touch /tmp/p'") && exp.Contains("--form-string 'a=@/etc/passwd'") && exp.Contains("-F 'f=@/tmp/up.bin'"), "curl export is safe in a shell");
        var back = Curl.Parse(Curl.Export(p.Spec));
        Check(back.Spec.Url == p.Spec.Url && back.Spec.Body.Raw == p.Spec.Body.Raw, "curl export → import round trip");
    }

    static void VariableTests()
    {
        var store = new VariableStore(new() { ["base"] = "https://e.io", ["t"] = "E" }, new() { ["t"] = "C", ["c"] = "1" }, new() { ["g"] = "G" });
        Check(store.ReplaceIn("{{base}}/{{ t }}/{{c}}/{{g}}/{{none}}") == "https://e.io/E/1/G/{{none}}", "variables: env → collection → globals, unknown kept");
        Check(store.ReplaceIn("{{t}}", new Dictionary<string, string> { ["t"] = "L" }) == "L", "variables: locals first");
        Check(Guid.TryParse(store.ReplaceIn("{{$guid}}"), out _), "variables: {{$guid}}");
        Check(JsonFormat.Pretty("{\"имя\":\"Ум 👋\",\"e\":{},\"v\":{{n}}}") == "{\n  \"имя\": \"Ум 👋\",\n  \"e\": {},\n  \"v\": {{n}}\n}", "JSON pretty keeps unicode and {{vars}}");
        Check(Redact.Url("https://u:p@x.io/a?token=abc&page=2") == "https://u:***@x.io/a?token=***&page=***", "logs: query values and passwords hidden");
        var info = VariableHint.Info("t", new[] { new VariableHint.Layer("Environment · Dev", new[] { new EnvVariable("t", "secret!", EnvValueType.secret) }) });
        Check(info.Secret && VariableHint.Describe(info).Contains("•") && !VariableHint.Describe(info).Contains("secret!"), "hover: secret values masked");
    }

    static async Task HttpTests(string b)
    {
        var fill = (string t) => t;
        var spec = new RequestSpec { Method = "POST", Url = b + "/echo?x=1" };
        spec.Body.Mode = BodyMode.raw; spec.Body.Raw = "{\"a\":1}";
        spec.Auth.Type = AuthType.bearer; spec.Auth.Token = "T0K";
        var r = await Http.Send(Http.Resolve(spec, fill), default);
        Check(r.Status == 200 && r.Text.Contains("\"authorization\":\"Bearer T0K\"") && r.Text.Contains("application/json"), "send: POST with bearer and JSON");
        Check(r.ReceivedAt <= DateTime.Now && r.DurationMs > 0, "send: arrival time and duration");

        foreach (var bad in new[] { "file:///etc/hosts", "file://localhost/etc/hosts", "ftp://x.io/a" })
        {
            bool refused;
            try { Http.Resolve(new RequestSpec { Url = bad }, fill); refused = false; } catch (SendException) { refused = true; }
            Check(refused, $"only http(s): {bad} refused");
        }
        bool Refused(RequestSpec s) { try { Http.Resolve(s, fill); return false; } catch (SendException) { return true; } }
        Check(Refused(new RequestSpec { Url = b, Method = "GET X" }), "method with space refused");
        Check(Refused(new RequestSpec { Url = b, Headers = new() { new("X-A", "1\r\nX-Evil: 2") } }), "header line break refused");
        Check(!Refused(new RequestSpec { Url = b, Headers = new() { new("Content-Type ", "a") } }), "header name trimmed");

        var follow = new RequestSpec { Url = b + "/redirect-same", Headers = new() { new("Authorization", "Bearer keep") } };
        follow.Settings.FollowRedirects = true;
        var same = await Http.Send(Http.Resolve(follow, fill), default);
        Check(same.Status == 200 && same.Text.Contains("Bearer keep"), "redirect on the same site keeps Authorization");
        follow.Url = b + "/redirect-other";
        var other = await Http.Send(Http.Resolve(follow, fill), default);
        Check(other.Status == 200 && !other.Text.Contains("Bearer keep"), "redirect to another site drops Authorization");
        follow.Settings.FollowRedirects = false;
        Check((await Http.Send(Http.Resolve(follow, fill), default)).Status == 302, "no redirects unless asked");

        var keep = Http.MaxBodyBytes;
        Http.MaxBodyBytes = 10 << 20;
        string? err = null;
        try { await Http.Send(Http.Resolve(new RequestSpec { Url = b + "/big" }, fill), default); } catch (SendException e) { err = e.Message; }
        Http.MaxBodyBytes = keep;
        Check(err?.Contains("bigger than 10 MB") == true, "endless or huge response stopped at the limit");

        var slow = new RequestSpec { Url = b + "/slow" };
        slow.Settings.TimeoutMs = 300;
        err = null;
        try { await Http.Send(Http.Resolve(slow, fill), default); } catch (SendException e) { err = e.Message; }
        Check(err?.Contains("timeout") == true, "timeout reported");
    }

    static async Task ScriptTests(string b)
    {
        var store = new VariableStore(new() { ["base"] = b }, new(), new());
        var spec = new RequestSpec { Method = "GET", Url = "{{base}}/echo" };
        var pre = """
            pm.environment.set("token", "abc" + pm.info.iteration);
            pm.variables.set("local", "LV");
            pm.request.headers.add({ key: "X-Id", value: "{{local}}" });
            pm.request.url.query.add({ key: "page", value: "2" });
            console.log("pre", JSON.stringify({ a: 1 }));
            const sig = CryptoJS.HmacSHA256("msg", "key").toString();
            pm.environment.set("sig", sig);
            pm.environment.set("b64", CryptoJS.enc.Base64.stringify(CryptoJS.enc.Utf8.parse("hi")));
            """;
        var post = """
            pm.test("status 200", () => pm.response.to.have.status(200));
            pm.test("json", () => { const j = pm.response.json(); pm.expect(j.method).to.eql("GET"); pm.expect(j.headers["x-id"]).to.equal("LV"); pm.expect(j.query).to.include("page=2"); });
            pm.test("fails", () => pm.expect(pm.response.code).to.equal(404));
            pm.test("async", async () => { const r = await Promise.resolve(5); pm.expect(r).to.be.above(4); });
            tests["legacy"] = responseCode.code === 200;
            pm.sendRequest(pm.environment.get("base") + "/echo?from=script", (err, res) => pm.globals.set("viaSend", res.json().query));
            setTimeout(() => pm.environment.set("timer", "ran"), 5);
            """;
        var ex = await RequestRunner.Run(new RunInput { Spec = spec, Scripts = new() { new Scripts { Pre = pre, Post = post } }, Context = new("R", "Dev", 3, 5) }, store, default);
        Check(ex.Error == null && ex.Response?.Status == 200, "scripts: request sent: " + ex.Error);
        Check(store.Get(VarScope.environment, "token") == "abc3", "scripts: pm.environment.set + iteration");
        Check(store.Get(VarScope.environment, "sig") == "2d93cbc1be167bcb1637a4a23cbff01a7878f0c50ee833954ea5221bb1b8c628", "scripts: CryptoJS.HmacSHA256");
        Check(store.Get(VarScope.environment, "b64") == "aGk=", "scripts: Base64 / Utf8");
        Check(ex.Logs.FirstOrDefault() == "pre {\"a\":1}", "scripts: console.log");
        var byName = ex.Tests.ToDictionary(t => t.Name);
        foreach (var n in new[] { "status 200", "json", "async", "legacy" }) Check(byName.TryGetValue(n, out var t) && t.Passed, $"scripts: test '{n}' passes {(byName.TryGetValue(n, out var t2) ? t2.Error : "missing")}");
        Check(byName.TryGetValue("fails", out var f) && !f.Passed && f.Error == "AssertionError: expected 200 to equal 404", "scripts: failing test message: " + (byName.TryGetValue("fails", out var f2) ? f2.Error : ""));
        Check(store.Get(VarScope.globals, "viaSend") == "?from=script", "scripts: pm.sendRequest");
        Check(store.Get(VarScope.environment, "timer") == "ran", "scripts: setTimeout");

        var syntax = await RequestRunner.Run(new RunInput { Spec = spec, Scripts = new() { new Scripts { Pre = "let x = ;" } } }, store, default);
        Check(syntax.Error?.Contains("Pre-request") == true && syntax.Response == null, "scripts: syntax error stops the request");
        var skip = await RequestRunner.Run(new RunInput { Spec = spec, Scripts = new() { new Scripts { Pre = "pm.execution.skipRequest()" } } }, store, default);
        Check(skip.Skipped && skip.Response == null, "scripts: skipRequest");
        var fileSend = ScriptRunner.Run(true, "pm.sendRequest('file:///etc/hosts', (e, r) => pm.environment.set('fileErr', String(e)))", ScriptRequest.From(spec), null, new(), store, new());
        Check(store.Get(VarScope.environment, "fileErr")?.Contains("Only http") == true, "scripts: pm.sendRequest can't read files: " + fileSend.Error + " / " + store.Get(VarScope.environment, "fileErr"));

        var keep = ScriptRunner.TimeLimit;
        ScriptRunner.TimeLimit = TimeSpan.FromSeconds(1);
        var sw = System.Diagnostics.Stopwatch.StartNew();
        var loop = ScriptRunner.Run(true, "while (true) {}", ScriptRequest.From(spec), null, new(), store, new());
        Check(loop.Error?.Contains("ran longer than 1 s") == true && sw.Elapsed.TotalSeconds < 5, "scripts: endless loop stopped: " + loop.Error);
        var waits = ScriptRunner.Run(true, "pm.sendRequest(pm.environment.get('base') + '/slow', (e, r) => pm.environment.set('slow', r.text()))", ScriptRequest.From(spec), null, new(), store, new());
        Check(waits.Error == null && store.Get(VarScope.environment, "slow") == "slow", "scripts: waiting for pm.sendRequest is not script time: " + waits.Error + " / " + store.Get(VarScope.environment, "slow"));
        ScriptRunner.TimeLimit = keep;
    }

    static void StorageTests()
    {
        var dir = Path.Combine(Path.GetTempPath(), "postix-selftest-" + Guid.NewGuid().ToString("N"));
        var box = new AesFileBox(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
        var ws = new Workspace();
        var env = new RequestEnvironment { Name = "Dev", Values = { new("token", "S3CRET-ENV", EnvValueType.secret), new("base", "https://x.io") } };
        ws.Environments.Add(env);
        ws.Globals.Add(new("g", "S3CRET-GLOBAL", EnvValueType.secret));
        ws.Collections.Add(new RequestCollection { Name = "C", Items = { Node.Request("r", new RequestSpec { Url = "{{base}}" }) } });
        ws.ActiveEnvironmentId = env.Id;
        new WorkspaceStore(dir, box).Save(ws);
        var text = string.Concat(Directory.GetFiles(dir, "*.json", SearchOption.AllDirectories).Select(File.ReadAllText));
        Check(!text.Contains("S3CRET") && !text.Contains("x.io") && !text.Contains("Dev"), "storage: every file encrypted, nothing readable");
        Check(Directory.GetFiles(dir, "*.json", SearchOption.AllDirectories).All(f => Sealed.IsSealed(File.ReadAllBytes(f))), "storage: every data file sealed");
        var (back, problems) = new WorkspaceStore(dir, box).Load();
        Check(problems.Count == 0 && back.Environments[0].Values[0].Value == "S3CRET-ENV" && back.Globals[0].Value == "S3CRET-GLOBAL" && back.ActiveEnvironmentId == env.Id, "storage: secrets read back");

        // Older plain file → moved; wrong key → kept, never overwritten
        var plainDir = dir + "-plain";
        Directory.CreateDirectory(Path.Combine(plainDir, "environments"));
        File.WriteAllText(Path.Combine(plainDir, "environments", env.Id + ".json"), Json.Write(env));
        var loaded = new WorkspaceStore(plainDir, box).Load().Item1;
        Check(loaded.Environments[0].Values[0].Value == "S3CRET-ENV" && !File.ReadAllText(Path.Combine(plainDir, "environments", env.Id + ".json")).Contains("S3CRET"), "storage: plain secrets moved out of the file");
        Check(Sealed.IsSealed(File.ReadAllBytes(Path.Combine(plainDir, "environments", env.Id + ".json"))) && !File.ReadAllText(Path.Combine(plainDir, "environments", env.Id + ".json")).Contains("x.io"), "storage: older plain files encrypted on load");
        var other = new AesFileBox(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
        Dictionary<string, byte[]> Snap() => Directory.GetFiles(dir, "*", SearchOption.AllDirectories).ToDictionary(f => f, File.ReadAllBytes);
        var before = Snap();
        var otherStore = new WorkspaceStore(dir, other);
        var (w2, p2) = otherStore.Load();
        otherStore.Save(w2);
        new WorkspaceStore(dir, other).Save(w2);
        var after = Snap();
        Check(p2.Any(p => p.Contains("another Windows user")) && before.Count == after.Count && before.All(p => after[p.Key].SequenceEqual(p.Value)),
              "storage: files another user can't open are never overwritten: " + string.Join(" | ", p2.Take(2)));
        Check(new WorkspaceStore(dir, box).Load().Item1.Environments.Count == 1, "storage: data still there for the right user");

        // Password files: the same format as the Mac version
        var plainJson = Encoding.UTF8.GetBytes("{\"info\":{\"name\":\"Shared\"},\"item\":[]}");
        var lockedText = PasswordFile.Lock(plainJson, "long enough pw", 20_000);
        Check(PasswordFile.IsLocked(lockedText) && PasswordFile.IsLocked(Encoding.UTF8.GetBytes(lockedText)) && !lockedText.Contains("Shared"), "password file: locked, nothing readable");
        Check(PasswordFile.Unlock(lockedText, "long enough pw").SequenceEqual(plainJson), "password file: opens with the password");
        try { PasswordFile.Unlock(lockedText, "long enough pX"); Check(false, "password file: wrong password refused"); }
        catch (PasswordFile.Failure f) { Check(f.Message == PasswordFile.WrongPassword, "password file: wrong password message"); }
        try { PasswordFile.Lock(plainJson, "short"); Check(false, "password file: short password refused"); }
        catch (PasswordFile.Failure f) { Check(f.Message == PasswordFile.ShortPassword, "password file: short password message"); }
        Check(!PasswordFile.IsLocked(plainJson), "password file: plain JSON isn't locked");
        const string macFile = """
            POSTIX-ENCRYPTED-1
            5RJ1BxUSCDfzAIXwEcQiKwAATiB70aqlfmcKa5f/mVuLwFu9PDa7+up1/tchRvoAZAZ2mMak14Po
            LL7ueHOEnPomy+3fCzLdjg==
            """;
        try { Check(Encoding.UTF8.GetString(PasswordFile.Unlock(macFile, "correct horse 1")) == "Postix ✓ cross-platform", "password file: a file made on the Mac opens"); }
        catch (Exception e) { Check(false, "password file: a file made on the Mac opens: " + e.Message); }
        Check(PasswordFile.LockedFileName("Bank.postman_collection.json") == "Bank.postman_collection.postix", "password file: file name");

        // "Encrypt data files" switched off: encrypted files are still read, and rewritten as plain JSON
        {
            var off = new WorkspaceStore(dir, box) { Seal = false };
            var (wOff, pOff) = off.Load();
            var files = Directory.GetFiles(dir, "*.json", SearchOption.AllDirectories).Where(f => !f.Contains("Trash")).ToList();
            Check(pOff.Count == 0 && wOff.Environments.Count == 1 && files.All(f => !Sealed.IsSealed(File.ReadAllBytes(f))) && files.Any(f => File.ReadAllText(f).Contains("x.io")),
                  "storage: encryption off rewrites the files plain");
            Check(!files.Any(f => File.ReadAllText(f).Contains("S3CRET")), "storage: secrets stay in secrets.bin with encryption off");
            new WorkspaceStore(dir, box).Load();
            Check(Directory.GetFiles(dir, "*.json", SearchOption.AllDirectories).All(f => Sealed.IsSealed(File.ReadAllBytes(f))), "storage: encryption on again seals them again");
        }

        // Deleted environment goes to Trash
        back.Environments.Clear();
        new WorkspaceStore(dir, box).Save(back);
        Check(Directory.GetFiles(Path.Combine(dir, "Trash")).Length == 1, "storage: deleted environment moved to Trash");

        // History encrypted
        var hs = new HistoryStore(dir, box);
        var ex = new Execution { Sent = new() { Method = "GET", Url = "https://x.io", Headers = new() { new("Authorization", "Bearer TOKEN-123") } }, Response = new HttpResult { Status = 200, Body = Encoding.UTF8.GetBytes("ok") } };
        hs.Save(new() { new HistoryItem { Name = "r", Spec = new RequestSpec(), Execution = ex } });
        var raw = File.ReadAllBytes(hs.File_);
        Check(!Encoding.UTF8.GetString(raw).Contains("TOKEN-123"), "history: file encrypted");
        Check(new HistoryStore(dir, box).Load().FirstOrDefault()?.Execution.Sent?.Headers[0].Value == "Bearer TOKEN-123", "history: reads back");
        Check(new HistoryStore(dir, other).Load().Count == 0 && Directory.GetFiles(dir, "history-unreadable-*").Length == 1, "history: wrong key → moved aside, not erased");
        foreach (var d in new[] { dir, plainDir }) try { Directory.Delete(d, true); } catch { }
    }

    static void PostmanTests()
    {
        var json = """
            {"info":{"name":"Bank","schema":"https://schema.getpostman.com/json/collection/v2.1.0/collection.json"},
             "auth":{"type":"bearer","bearer":[{"key":"token","value":"{{token}}"}]},
             "variable":[{"key":"v","value":"1"}],
             "item":[{"name":"Folder","item":[{"name":"Pay","request":{"method":"POST","url":{"raw":"{{base}}/pay"},"header":[{"key":"X","value":"1","disabled":true}],
               "body":{"mode":"raw","raw":"{\"a\":1}","options":{"raw":{"language":"json"}}}},
               "event":[{"listen":"test","script":{"exec":["pm.test('ok', () => {});"]}}]}]}]}
            """;
        var r = Postman.Import(json);
        var pay = r.Collection!.AllNodes().First(n => n.Name == "Pay");
        Check(r.Collection.Name == "Bank" && pay.Spec!.Method == "POST" && pay.Spec.Url == "{{base}}/pay" && !pay.Spec.Headers[0].Enabled, "postman: collection imported");
        Check(pay.Spec.Auth.Type == AuthType.bearer && pay.Spec.Auth.Token == "{{token}}", "postman: collection auth inherited");
        Check(pay.Scripts.Post.Contains("pm.test") && r.Note?.Contains("script") == true, "postman: scripts imported, with a warning");
        var again = Postman.Import(Postman.ExportCollection(r.Collection)).Collection!;
        Check(again.AllNodes().First(n => n.Name == "Pay").Spec!.Body.Raw == "{\"a\":1}", "postman: export → import round trip");
        var env = new RequestEnvironment { Name = "Dev", Values = { new("a", "1"), new("s", "x", EnvValueType.secret), new("pre", "console.log(1)", EnvValueType.preScript) } };
        var e2 = Postman.Import(Postman.ExportEnvironment(env)).Environment!;
        Check(e2.Values.Select(v => v.Type).SequenceEqual(env.Values.Select(v => v.Type)), "postman: environment round trip keeps types");
        Check(Postman.Import("curl https://x.io").Request?.Url == "https://x.io", "import: curl text");
    }

    static void VariableNameTests()
    {
        Check(VariableHint.SuggestName("{\n  \"cardId\": \"") == "cardId", "suggest: JSON string value");
        Check(VariableHint.SuggestName("{\"amount\": ") == "amount", "suggest: JSON number value");
        Check(VariableHint.SuggestName("https://x.io/pay?id=1&amount=") == "amount", "suggest: query parameter");
        Check(VariableHint.SuggestName("X-Request-Id: ") == "X-Request-Id", "suggest: header line");
        Check(VariableHint.SuggestName("https://x.io/") == "", "suggest: nothing to go by");
        Check(VariableHint.ValidName("  token ") == "token" && VariableHint.ValidName("{{x}}") == null && VariableHint.ValidName(" ") == null && VariableHint.ValidName("$guid") == null,
              "variable names: trimmed; braces, empty and $ refused");
    }

    static void BugReportTests()
    {
        var home = @"C:\Users\someone";
        var line = @"2026-12-11 10:00:00.000 INFO [send] POST https://pay.bank.example/v1/card?token=abc → 200, environment: Prod Bank, C:\Users\someone\AppData\Roaming\Postix ""Payments to Ivan"" ivan@bank.example";
        var c = BugReport.Clean(line, home);
        Check(!c.Contains("bank.example") && c.Contains("https://‹host›/v1/card?‹query›"), "bug report: host and query hidden: " + c);
        Check(!c.Contains("someone") && !c.Contains("Ivan") && !c.Contains("Prod Bank") && !c.Contains("ivan@"), "bug report: user folder, names, e-mail hidden");
        var log = string.Join("\n", Enumerable.Range(1, 500).Select(i => $"line {i} GET https://h.example/p"));
        var r = BugReport.Build("Send hangs\nwhen the body is big & has + signs", "1.1.0", "Windows 11", log, home);
        Check(r.Title == "Send hangs" && r.Body.Contains("line 500") && !r.Body.Contains("line 300 ") && r.Body.Contains("Postix 1.1.0"), "bug report: title, last 200 lines, version");
        var url = BugReport.IssueUrl(r);
        Check(url.Length <= BugReport.MaxUrlLength && url.StartsWith("https://github.com/Bryal52/Postix/issues/new?title=Send%20hangs"), "bug report: link fits: " + url.Length);
        var body = Uri.UnescapeDataString(url.Split("&body=")[1].Split("&labels=")[0]);
        Check(body.Contains("big & has + signs") && body.Contains("line 500"), "bug report: body survives the link, newest lines kept");
        Check(BugReport.IssueUrl(BugReport.Build(new string('w', 20000), "1", "s", log)).Length <= BugReport.MaxUrlLength, "bug report: a very long description still fits");
    }

}
