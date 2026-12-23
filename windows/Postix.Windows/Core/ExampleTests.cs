using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace Postix.Core;

/// Saved response examples, their Postman round trip, and the mock server (the same checks as ExampleTests.swift).
public static partial class SelfTest
{
    static async Task ExampleTests()
    {
        ExampleModelTests();
        MockMatcherTests();
        await MockServerTests();
    }

    static ResponseExample Ex(string name, string url, int status, string body, string method = "GET") =>
        new(name, new ResponseExample.RequestPart { Method = method, Url = url }, status,
            new List<Header> { new("Content-Type", "application/json"), new("X-Mock-Test", "yes"), new("Content-Encoding", "gzip") }, Encoding.UTF8.GetBytes(body));

    static RequestCollection SampleExampleCollection()
    {
        var users = Node.Request("Get user", new RequestSpec { Method = "GET", Url = "{{baseUrl}}/users/{{id}}" });
        users.Examples = new() { Ex("200 OK", "{{baseUrl}}/users/{{id}}", 200, "{\"id\":1,\"name\":\"Ann\"}"), Ex("Not found", "{{baseUrl}}/users/{{id}}", 404, "{\"error\":\"no user\"}") };
        var me = Node.Request("Me", new RequestSpec { Url = "https://api.example.com/users/me" });
        me.Examples = new() { Ex("Me", "https://api.example.com/users/me", 200, "{\"me\":true}") };
        var search = Node.Request("Search", new RequestSpec { Url = "{{baseUrl}}/search?q=cats" });
        search.Examples = new() { Ex("Cats", "{{baseUrl}}/search?q=cats", 200, "cats"), Ex("Dogs", "{{baseUrl}}/search?q=dogs", 200, "dogs") };
        var create = Node.Request("Create", new RequestSpec { Method = "POST", Url = "{{baseUrl}}/orders/:orderId/items" });
        create.Examples = new() { Ex("Created", "{{baseUrl}}/orders/:orderId/items", 201, "{}", "POST") };
        return new RequestCollection { Name = "Mock-COLL", Items = { users, Node.Folder("F", new[] { me, search }), create } };
    }

    static void ExampleModelTests()
    {
        var plain = Json.Write(Node.Request("N", new RequestSpec()), false);
        Check(!plain.Contains("examples"), "examples: a request without examples writes no key (files stay as before)");
        var old = Json.Read<Node>("{\"id\":\"5b3c1d8e-0000-4000-8000-000000000001\",\"name\":\"Old\",\"spec\":{\"method\":\"GET\",\"url\":\"\"}}");
        Check(old?.Name == "Old" && old.Examples == null, "examples: a request saved before examples existed still loads");

        var c = SampleExampleCollection();
        var back = Json.Clone(c);
        Check(Json.Write(back) == Json.Write(c) && back.AllExamples().Count() == 6, "examples: survive saving and loading");
        var bin = new ResponseExample("b", new ResponseExample.RequestPart { Url = "/" }, 200, new(), new byte[] { 0xFF, 0x00, 0xFE });
        Check(bin.Binary && bin.BodyData.SequenceEqual(new byte[] { 0xFF, 0x00, 0xFE }), "examples: binary bodies are kept byte for byte");
        var big = new ResponseExample("big", new ResponseExample.RequestPart { Url = "/" }, 200, new(), Enumerable.Repeat((byte)0x61, ResponseExample.BodyLimit + 10).ToArray());
        Check(big.Truncated && big.BodyData.Length == ResponseExample.BodyLimit, "examples: bodies over 1 MB are cut and marked");
        Check(!new ResponseExample("s", new ResponseExample.RequestPart { Url = "/" }, 200, new(), Encoding.UTF8.GetBytes("hi")).Truncated, "examples: small bodies are not marked as cut");
        var cyr = Encoding.UTF8.GetBytes(new string('я', ResponseExample.BodyLimit / 2 + 5));
        var cut = new ResponseExample("c", new ResponseExample.RequestPart { Url = "/" }, 200, new(), cyr);
        Check(cut.Truncated && !cut.Binary && cut.Body.All(ch => ch == 'я'), "examples: a cut in the middle of a letter keeps text, not base64");

        var spec = new RequestSpec { Method = "POST", Url = "{{baseUrl}}/pay", Headers = { new KV("Authorization", "Bearer {{token}}"), new KV("X-Off", "1", enabled: false) } };
        spec.Body.Mode = BodyMode.raw; spec.Body.Raw = "{\"amount\":{{amount}}}";
        var tr = ResponseExample.RequestPart.From(spec);
        Check(tr.Url == "{{baseUrl}}/pay" && tr.Headers.Count == 1 && tr.Headers[0].Value == "Bearer {{token}}" && tr.Body == "{\"amount\":{{amount}}}",
            "examples: the saved request keeps {{variables}} unresolved and skips disabled headers");

        // Duplicating a request gives its examples new ids
        var first = SampleExampleCollection().Items[0];
        var copy = Json.Clone(first);
        copy.RenewExampleIds();
        Check(copy.Examples!.Count == 2 && copy.Examples!.Select(e => e.Id).Intersect(first.Examples!.Select(e => e.Id)).Count() == 0, "examples: duplicated request gets fresh example ids");

        // Postman v2.1: the item's "response" array, both ways
        var json = Postman.ExportCollection(c);
        var obj = JsonNode.Parse(json)!;
        var resp = obj["item"]![0]!["response"]![0]!;
        Check(resp["code"]!.GetValue<int>() == 200 && resp["name"]!.GetValue<string>() == "200 OK" && resp["originalRequest"]!["url"]!.GetValue<string>() == "{{baseUrl}}/users/{{id}}"
              && resp["header"]![0]!["key"]!.GetValue<string>() == "Content-Type" && resp["body"]!.GetValue<string>() == "{\"id\":1,\"name\":\"Ann\"}" && resp["status"]!.GetValue<string>().Length > 0,
            "examples: exported as Postman's response array (name, code, status, header, body, originalRequest)");
        var again = Postman.Import(json).Collection;
        string Sig(RequestCollection x) => string.Join("|", x.AllExamples().Select(p => $"{p.example.Name};{p.example.Status};{p.example.Body};{p.example.Request.Url};{p.example.Request.Method}"));
        Check(again != null && Sig(again) == Sig(c) && again.AllExamples().First().example.Headers.Count == 3, "examples: Postman export → import round trip");
        var binColl = new RequestCollection { Name = "B", Items = { new Node { Name = "B", Spec = new(), Examples = new() { bin } } } };
        Check(Postman.Import(Postman.ExportCollection(binColl)).Collection?.AllExamples().First().example.BodyData.SequenceEqual(new byte[] { 0xFF, 0x00, 0xFE }) == true,
            "examples: binary example survives the Postman round trip");
        var pm = "{\"info\":{\"name\":\"P\",\"schema\":\"https://schema.getpostman.com/json/collection/v2.1.0/collection.json\"},\"item\":[{\"name\":\"R\",\"request\":{\"method\":\"GET\",\"url\":{\"raw\":\"{{base}}/a\"}},\"response\":[{\"name\":\"Ok one\",\"originalRequest\":{\"method\":\"GET\",\"url\":{\"raw\":\"{{base}}/a?x=1\"},\"header\":[]},\"status\":\"OK\",\"code\":200,\"_postman_previewlanguage\":\"json\",\"header\":[{\"key\":\"Content-Type\",\"value\":\"application/json\"}],\"body\":\"{\\\"a\\\":1}\"}]}]}";
        var pmc = Postman.Import(pm).Collection?.AllExamples().FirstOrDefault().example;
        Check(pmc?.Name == "Ok one" && pmc.Request.Url == "{{base}}/a?x=1" && pmc.Body == "{\"a\":1}", "examples: Postman's own response format imports");

        // Examples live inside collection files, so data-file encryption covers them
        var dir = Path.Combine(Path.GetTempPath(), "postix-ex-" + Guid.NewGuid().ToString("N"));
        try
        {
            var secret = SampleExampleCollection();
            secret.AllExamples().First().example.Body = "EXAMPLE-BODY-SECRET-42";
            var box = new AesFileBox(RandomNumberGenerator.GetBytes(32));
            new WorkspaceStore(dir, box) { Seal = true }.Save(new Workspace { Collections = { secret } });
            var raw = string.Join("", Directory.GetFiles(dir, "*", SearchOption.AllDirectories).Select(f => Encoding.UTF8.GetString(File.ReadAllBytes(f))));
            Check(raw.Length > 0 && !raw.Contains("EXAMPLE-BODY-SECRET-42") && !raw.Contains("Not found"), "examples: encrypted with the collection file");
            var (loaded, _) = new WorkspaceStore(dir, box) { Seal = true }.Load();
            Check(loaded.Collections.FirstOrDefault()?.AllExamples().First().example.Body == "EXAMPLE-BODY-SECRET-42", "examples: read back from the encrypted file");
        }
        finally { try { Directory.Delete(dir, true); } catch { } }
    }

    static void MockMatcherTests()
    {
        var m = new MockMatcher(SampleExampleCollection());
        MockMatcher.Reply Get(string target, string method = "GET", params Header[] headers) => m.Match(method, target, headers.ToList());

        var r = Get("/users/42");
        Check(r.Status == 200 && Encoding.UTF8.GetString(r.Body) == "{\"id\":1,\"name\":\"Ann\"}" && r.ExampleName == "200 OK", "mock: {{var}} segment matches any value; first example wins a tie");
        Check(r.Headers.Any(h => h.Name == "X-Mock-Test" && h.Value == "yes") && r.Headers.Any(h => h.Name == "Content-Length" && h.Value == "21") && !r.Headers.Any(h => h.Name == "Content-Encoding"),
            "mock: example headers served, Content-Length fixed, Content-Encoding dropped");
        Check(Get("/users/me").ExampleName == "Me", "mock: literal segment beats a variable one; host is ignored");
        Check(Get("/users/42", "GET", new Header("x-mock-response-name", "not found")).Status == 404 && Get("/users/42", "GET", new Header("X-Mock-Response-Name", "Not found")).ExampleName == "Not found",
            "mock: x-mock-response-name picks an example by name");
        Check(Get("/search?q=dogs").ExampleName == "Dogs" && Get("/search?q=cats").ExampleName == "Cats", "mock: the example whose query matches is preferred");
        Check(Get("/search").ExampleName == "Cats", "mock: without a query the first example is used");
        Check(Get("/orders/7/items", "POST").Status == 201, "mock: :param segment matches any value");
        Check(Get("/orders/7/items", "GET").Status == 404, "mock: the method must match");
        Check(Get("/users/42", "HEAD").Status == 200 && Get("/users/42", "HEAD").Body.Length == 0, "mock: HEAD uses the GET example without a body");
        Check(Get("/users%2F42").Status == 404 && Get("/users/%41nn").Status == 200, "mock: percent-encoded paths are decoded per segment");
        var miss = Get("/nope");
        var o = JsonNode.Parse(miss.Body)!;
        var routes = o["routes"]!.AsArray().Select(x => x!.GetValue<string>()).ToList();
        Check(miss.Status == 404 && miss.ExampleName == null && o["error"]!.GetValue<string>().Contains("GET /nope")
              && routes.Contains("GET /users/{{id}} → 200 (200 OK)") && routes.Contains("POST /orders/:orderId/items → 201 (Created)") && routes.Count == 6,
            "mock: no match → 404 JSON listing the routes: " + string.Join("; ", routes));
        var empty = new MockMatcher(new RequestCollection { Name = "E" }).Match("GET", "/", new());
        Check(empty.Status == 404 && Encoding.UTF8.GetString(empty.Body).Contains("Save as Example"), "mock: empty collection explains how to add examples");
    }

    /// Starts on `port`, or on the next free one when somebody takes it first.
    static int StartOnFreePort(MockServer server, int port)
    {
        for (var attempt = 1; ; attempt++)
        {
            try { server.Start(port); return port; }
            catch (MockServerException) when (attempt < 10) { port = MockServer.FreePort(port + 1); }
        }
    }

    static async Task MockServerTests()
    {
        using var server = new MockServer(SampleExampleCollection());
        var port = MockServer.FreePort(4010);
        Check(port >= 4010, "mock server: finds a free port from 4010");
        var hits = new List<MockHit>();
        server.Hit += h => { lock (hits) hits.Add(h); };
        try { port = StartOnFreePort(server, port); } catch (Exception e) { Check(false, "mock server: starts: " + e.Message); return; }
        Check(!MockServer.IsFree(port), "mock server: the port is taken while running");
        using (var other = new MockServer(new RequestCollection { Name = "x" }))
        {
            try { other.Start(port); Check(false, "mock server: a busy port is refused"); }
            catch (MockServerException e) { Check(e.Message == $"Port {port} is already in use. Pick another one.", "mock server: a busy port is refused with a clear error"); }
        }

        // Through Postix's own sending code, keep-alive included
        async Task<HttpResult?> Send(string path, string method = "GET", Dictionary<string, string>? headers = null, string? body = null)
        {
            var req = new ResolvedRequest { Method = method, Url = new Uri($"http://127.0.0.1:{port}{path}"), TimeoutMs = 10_000, Body = body == null ? null : Encoding.UTF8.GetBytes(body) };
            foreach (var (k, v) in headers ?? new()) req.Headers.Add(new(k, v));
            try { return await Http.Send(req, default); } catch { return null; }
        }
        var a = await Send("/users/42");
        Check(a?.Status == 200 && a.Text == "{\"id\":1,\"name\":\"Ann\"}" && a.Header("X-Mock-Test") == "yes" && a.Header("Content-Type") == "application/json",
            "mock server: status, headers and body served byte for byte");
        Check((await Send("/orders/9/items", "POST", new() { ["Content-Type"] = "application/json" }, "{\"qty\":2}"))?.Status == 201, "mock server: POST with a body");
        Check((await Send("/users/1", headers: new() { ["x-mock-response-name"] = "Not found" }))?.Status == 404, "mock server: x-mock-response-name over HTTP");
        var miss = await Send("/missing");
        Check(miss?.Status == 404 && miss.Text.Contains("routes"), "mock server: unknown route → 404 with routes");

        // Raw socket: two requests on one connection (keep-alive), then Connection: close
        var raw = RawExchange(port, "GET /users/me HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\nGET /search?q=dogs HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n");
        Check(raw.Split("HTTP/1.1 200").Length == 3 && raw.Contains("{\"me\":true}") && raw.EndsWith("dogs"), "mock server: keep-alive serves two requests on one connection");

        // New examples are served without a restart
        var c2 = SampleExampleCollection();
        var extra = Node.Request("Health", new RequestSpec { Url = "/health" });
        extra.Examples = new() { new ResponseExample("up", new ResponseExample.RequestPart { Url = "/health" }, 200, new(), Encoding.UTF8.GetBytes("up")) };
        c2.Items.Add(extra);
        server.Update(c2);
        Check((await Send("/health"))?.Text == "up", "mock server: picks up new examples while running");

        await Task.Delay(100);
        List<MockHit> log; lock (hits) log = hits.ToList();
        Check(log.Count >= 6 && log.Any(h => h.Method == "POST" && h.Path == "/orders/9/items" && h.Status == 201 && h.Example == "Created") && log.Any(h => h.Path == "/missing" && h.Example == null),
            "mock server: every request is logged with its example");
        server.Stop();
        Check(!server.IsRunning && await Send("/users/1") == null, "mock server: stops and frees the port");
        Check(MockServer.IsFree(port), "mock server: port free after stop");
    }

    static string RawExchange(int port, string text)
    {
        using var c = new TcpClient();
        c.Connect(IPAddress.Loopback, port);
        c.ReceiveTimeout = 5000;
        var s = c.GetStream();
        s.Write(Encoding.UTF8.GetBytes(text));
        using var ms = new MemoryStream();
        var buf = new byte[4096];
        try { int n; while ((n = s.Read(buf)) > 0) ms.Write(buf, 0, n); } catch { }
        return Encoding.UTF8.GetString(ms.ToArray());
    }
}
