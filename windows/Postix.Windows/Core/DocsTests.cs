using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace Postix.Core;

/// Collection documentation: Markdown, secrets, gRPC calls, descriptions in Postman (the same checks as DocsTests.swift).
public static partial class SelfTest
{
    static void DocsTests()
    {
        // Markdown
        string Md(string s) => Markdown.Html(s);
        var h1 = Md("# Title\nText **bold** and *it* and `code`");
        Check(h1 == "<h1>Title</h1>\n<p>Text <strong>bold</strong> and <em>it</em> and <code>code</code></p>", "docs md: heading, bold, italic, code: " + h1);
        Check(Md("- one\n- two\n\n1. a\n2. b") == "<ul><li>one</li><li>two</li></ul>\n<ol><li>a</li><li>b</li></ol>", "docs md: lists");
        Check(Md("```json\n{\"a\": \"<b>\"}\n```") == "<pre><code class=\"language-json\">{&quot;a&quot;: &quot;&lt;b&gt;&quot;}</code></pre>", "docs md: fenced code escaped");
        var table = Md("| Name | Type |\n|---|:---:|\n| id | int |");
        Check(table == "<table><thead><tr><th>Name</th><th style=\"text-align:center\">Type</th></tr></thead><tbody><tr><td>id</td><td style=\"text-align:center\">int</td></tr></tbody></table>", "docs md: table: " + table);
        Check(Md("[docs](https://ex.test/a?b=1&c=2)") == "<p><a href=\"https://ex.test/a?b=1&amp;c=2\" target=\"_blank\" rel=\"noopener noreferrer\">docs</a></p>", "docs md: link");
        Check(Md("[x](javascript:alert(1))") == "<p>x)</p>" || !Md("[x](javascript:alert(1))").Contains("href"), "docs md: javascript: links dropped");
        Check(Md("<script>alert(1)</script> & \"q\"") == "<p>&lt;script&gt;alert(1)&lt;/script&gt; &amp; &quot;q&quot;</p>", "docs md: raw HTML is text");
        Check(Md("> quote\n\n---\n~~old~~") == "<blockquote><p>quote</p></blockquote>\n<hr>\n<p><del>old</del></p>", "docs md: quote, rule, strike");
        Check(Md("snake_case_name stays") == "<p>snake_case_name stays</p>", "docs md: underscores inside words");
        Check(Md("line one  \nline two") == "<p>line one<br>\nline two</p>", "docs md: hard break");
        var attr = Md("[a\" onmouseover=\"x](https://ex.test)");
        Check(attr.Contains("&quot;") && !attr.Contains("\" onmouseover"), "docs md: quotes can't break out of attributes");

        // Secrets helpers
        var masked = CollectionDocs.MaskJson("{\"login\":\"ann\",\"password\":\"p@ss\",\"pin\":1234,\"accessToken\":\"{{token}}\",\"n\":{\"api_key\":\"k\"}}");
        Check(masked == "{\"login\":\"ann\",\"password\":\"<hidden>\",\"pin\":\"<hidden>\",\"accessToken\":\"{{token}}\",\"n\":{\"api_key\":\"<hidden>\"}}",
              "docs: JSON secret fields hidden, references kept: " + masked);

        // A collection with everything
        var login = new RequestSpec { Method = "POST", Url = "{{baseUrl}}/v1/login?client=mobile&api_key=LIVEKEY123" };
        login.Headers = new() { new KV("Content-Type", "application/json"), new KV("X-Api-Key", "HEADERKEY999"), new KV("Cookie", "sid=COOKIE777"), new KV("X-Trace", "{{trace}}") };
        login.Body.Mode = BodyMode.raw; login.Body.Language = RawLanguage.json;
        login.Body.Raw = "{\"username\":\"ann\",\"password\":\"RAWPASS42\",\"device\":\"{{device}}\"}";
        login.Auth.Type = AuthType.basic; login.Auth.Username = "ann"; login.Auth.Password = "BASICPASS55";
        var r1 = Node.Request("Log in <script>alert('x')</script>", login);
        r1.Desc = "Signs in. Returns a **token**.\n\n| Field | Meaning |\n|---|---|\n| token | session |";
        var ex = new ResponseExample("200 OK",
            new ResponseExample.RequestPart { Method = "POST", Url = "{{baseUrl}}/v1/login?api_key=EXKEY321", Headers = { new Header("Authorization", "Bearer EXAMPLEBEARER") }, Body = "{\"password\":\"EXPASS\"}" },
            200, new List<Header> { new("Content-Type", "application/json"), new("Set-Cookie", "sid=SETCOOKIE88") },
            Encoding.UTF8.GetBytes("{\"user\":{\"id\":7,\"name\":\"Ann & Co\"},\"access_token\":\"RESPTOKEN66\"}")) { DurationMs = 12 };
        r1.Examples = new() { ex };
        var get = new RequestSpec { Url = "{{baseUrl}}/v1/orders/:orderId?expand=items" };
        get.Auth.Type = AuthType.bearer; get.Auth.Token = "BEARERLIVE11";
        var r2 = Node.Request("Order", get);
        var key = new RequestSpec { Url = "{{baseUrl}}/v1/rates" };
        key.Auth.Type = AuthType.apikey; key.Auth.ApiKey = "X-Key"; key.Auth.ApiValue = "{{rateKey}}";
        var r3 = Node.Request("Rates", key);
        var folder = Node.Folder("Auth & \"Orders\"", new[] { r1, r2 });
        folder.Desc = "Everything about *signing in*.";
        var coll = new RequestCollection { Name = "Shop <API>", Variables = { new KV("baseUrl", "https://api.shop.test"), new KV("adminToken", "COLLTOKEN33") }, Items = { folder, r3 } };
        coll.Desc = "# Shop\nThe API for the **mobile app**.";
        var env = new RequestEnvironment { Name = "Dev", Values = { new("device", "iphone-15"), new("rateKey", "ENVRATEKEY44"), new("trace", "SECRETTRACE22", EnvValueType.secret) } };

        var plain = CollectionDocs.Html(coll, new CollectionDocs.Options { Environment = env });
        var filled = CollectionDocs.Html(coll, new CollectionDocs.Options { Environment = env, FillValues = true, Generated = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000).LocalDateTime });
        var secrets = new[] { "LIVEKEY123", "HEADERKEY999", "COOKIE777", "RAWPASS42", "BASICPASS55", "EXKEY321", "EXAMPLEBEARER", "EXPASS",
            "SETCOOKIE88", "RESPTOKEN66", "BEARERLIVE11", "ENVRATEKEY44", "SECRETTRACE22", "COLLTOKEN33", Convert.ToBase64String(Encoding.UTF8.GetBytes("ann:BASICPASS55")) };
        foreach (var (name, page) in new[] { ("plain", plain), ("filled", filled) })
        {
            var leaked = secrets.Where(page.Contains).ToList();
            Check(leaked.Count == 0, $"docs ({name}): no secret in the page: {string.Join(", ", leaked)}");
            Check(!page.Contains("<script>alert") && page.Contains("Log in &lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;"), $"docs ({name}): names escaped");
            Check(page.Contains("Shop &lt;API&gt;") && page.Contains("Auth &amp; &quot;Orders&quot;"), $"docs ({name}): collection and folder names escaped");
            Check(page.StartsWith("<!DOCTYPE html>") && !page.Contains("http://cdn") && !page.Contains("https://cdn") && !page.Contains("<link "), $"docs ({name}): self-contained, no CDN");
            Check(page.Split("<article class=\"req\"").Length - 1 == 3, $"docs ({name}): every request documented");
            Check(!page.Contains("RESPTOKEN66") && page.Contains("&quot;Ann &amp; Co&quot;"), $"docs ({name}): example body shown, escaped");
            Check(page.Contains("<td><code>Set-Cookie</code></td><td>&lt;hidden&gt;</td>"), $"docs ({name}): Set-Cookie hidden");
            Check(page.Contains("Path variables") && page.Contains(":orderId"), $"docs ({name}): path variables");
            Check(page.Contains("<strong>mobile app</strong>") && page.Contains("<em>signing in</em>") && page.Contains("<th>Field</th>"), $"docs ({name}): descriptions rendered");
            Check(page.Contains(">cURL<") && page.Contains(">Java<") && page.Contains(">JavaScript<") && page.Contains(">Python<"), $"docs ({name}): snippet tabs");
            Check(page.Contains("{{rateKey}}") || page.Contains("&lt;api-key&gt;"), $"docs ({name}): api key value as reference");
            Check(page.Contains($"id=\"r-{r1.Id.ToString().ToUpperInvariant()}\"") && page.Contains($"href=\"#r-{r1.Id.ToString().ToUpperInvariant()}\""), $"docs ({name}): anchors as on the Mac");
        }
        Check(plain.Contains("{{baseUrl}}/v1/orders") && !plain.Contains("https://api.shop.test/v1/orders"), "docs: variables kept by default");
        Check(filled.Contains("https://api.shop.test/v1/orders") && filled.Contains("iphone-15"), "docs: values filled when asked");
        Check(filled.Contains("{{trace}}") && filled.Contains("{{rateKey}}"), "docs: secret and credential variables never filled");
        Check(filled.Contains("Environment: <b>Dev</b> · values filled in") && filled.Contains("Generated 15 Jan 2027"), "docs: header meta");
        Check(filled.Contains("<td><code>adminToken</code></td><td><span class=\"secret\">secret</span>"), "docs: secret-looking collection variable marked secret");

        // gRPC requests: shown as calls, no HTTP code samples (the hook reads RequestSpec.Grpc in the app)
        var keep = CollectionDocs.GrpcOf;
        CollectionDocs.GrpcOf = s => s.Method != "GRPC" ? null : new DocsGrpc
        {
            Url = "{{grpcHost}}", Method = "shop.v1.Orders/Create",
            Metadata = new() { new KV("authorization", "Bearer GRPCSECRET1"), new KV("x-request-id", "{{rid}}") },
            Message = "{\"sku\":\"A-1\",\"pin\":\"GRPCPIN2\"}\n---\n{\"sku\":\"B-2\"}", Timeout = 30,
        };
        try
        {
            var gr = Node.Request("Create (gRPC)", new RequestSpec { Method = "GRPC" });
            var gc = new RequestCollection { Name = "RPC", Variables = { new KV("grpcHost", "localhost:50051") }, Items = { gr } };
            var gp = CollectionDocs.Html(gc, new CollectionDocs.Options { FillValues = true });
            Check(gp.Contains("m m-grpc\">gRPC</span>Create (gRPC)") && gp.Contains("shop.v1.Orders") && gp.Contains("<td><code>Method</code></td><td>Create</td>"), "docs: gRPC call documented with service and method");
            Check(!gp.Contains("class=\"tabs\"") && !gp.Contains("curl "), "docs: no HTTP code samples for gRPC");
            Check(!gp.Contains("GRPCSECRET1") && !gp.Contains("GRPCPIN2") && gp.Contains("{{rid}}"), "docs: gRPC metadata and message secrets hidden");
            Check(gp.Contains("Messages <span class=\"count\">2</span>") && gp.Contains("<td><code>Deadline</code></td><td>30 s</td>"), "docs: client-streaming messages listed, deadline");
        }
        finally { CollectionDocs.GrpcOf = keep; }
        // The default hook reads nothing from a plain HTTP request, and reads RequestSpec.Grpc when the app has it
        Check(CollectionDocs.GrpcOf(new RequestSpec()) == null, "docs: HTTP requests are not gRPC");
        var real = new RequestSpec { Method = "GRPC" };
        var gp2 = real.GetType().GetProperty("Grpc");
        if (gp2 != null)
        {
            var spec = Activator.CreateInstance(gp2.PropertyType)!;
            void Set(string n, object v) => spec.GetType().GetProperty(n)?.SetValue(spec, v);
            Set("Url", "grpcs://pay.test:443"); Set("Method", "bank.v1.Payments/Transfer"); Set("Timeout", 12.5);
            Set("Metadata", new List<KV> { new("authorization", "Bearer REALGRPCSECRET") });
            gp2.SetValue(real, spec);
            var d = CollectionDocs.GrpcOf(real);
            var page = CollectionDocs.Html(new RequestCollection { Name = "R", Items = { Node.Request("Transfer", real) } });
            Check(d?.Url == "grpcs://pay.test:443" && d.Method == "bank.v1.Payments/Transfer" && d.Timeout == 12.5 && d.Source == "reflection"
                  && page.Contains("<td><code>Transport</code></td><td>TLS</td>") && !page.Contains("REALGRPCSECRET"), "docs: real gRPC requests read from RequestSpec.Grpc");
        }

        // Postman round trip keeps descriptions
        var back = Postman.ImportCollection((System.Text.Json.Nodes.JsonObject)System.Text.Json.Nodes.JsonNode.Parse(Postman.ExportCollection(coll))!);
        Check(back.Desc == coll.Desc, "docs: collection description survives Postman export/import");
        var bf = back.Items.FirstOrDefault();
        Check(bf != null && bf.IsFolder && bf.Desc == folder.Desc && bf.Items.FirstOrDefault()?.Desc == r1.Desc, "docs: folder and request descriptions survive");
        var described = Postman.ImportCollection((System.Text.Json.Nodes.JsonObject)System.Text.Json.Nodes.JsonNode.Parse(
            "{\"info\":{\"name\":\"P\",\"description\":{\"content\":\"From *Postman*\",\"type\":\"text/markdown\"}},\"item\":[{\"name\":\"R\",\"description\":\"On the item\",\"request\":{\"method\":\"GET\",\"url\":\"https://x.test\"}}]}")!);
        Check(described.Desc == "From *Postman*" && described.Items[0].Desc == "On the item", "docs: Postman description objects and item-level descriptions read");
        // Old files without the key still load; descriptions are saved in the collection file
        var old = Json.Read<RequestCollection>("{\"id\":\"" + Guid.NewGuid() + "\",\"name\":\"Old\",\"variables\":[],\"scripts\":{\"pre\":\"\",\"post\":\"\"},\"items\":[{\"name\":\"F\",\"isFolder\":true,\"items\":[]}]}");
        Check(old != null && old.Desc == "" && old.Items[0].Desc == "", "docs: collections saved before descriptions still open");
        var noDesc = Json.Write(new RequestCollection { Name = "N", Items = { Node.Request("R", new RequestSpec()) } });
        Check(!noDesc.Contains("description"), "docs: no description key written when there is none");
        var round = Json.Read<RequestCollection>(Json.Write(coll));
        Check(round?.Desc == coll.Desc && round.Items[0].Desc == folder.Desc && round.Items[0].Items[0].Desc == r1.Desc, "docs: descriptions saved in the collection file");

        // Big collection
        var big = new RequestCollection { Name = "Big" };
        for (int f = 1; f <= 30; f++)
        {
            var items = new List<Node>();
            for (int i = 1; i <= 400; i++)
            {
                var sp = new RequestSpec { Method = i % 3 == 0 ? "POST" : "GET", Url = $"{{{{baseUrl}}}}/v{f}/items/{i}?page=1" };
                if (i % 3 == 0) { sp.Body.Mode = BodyMode.raw; sp.Body.Raw = $"{{\"amount\":{i},\"currency\":\"UZS\"}}"; }
                items.Add(Node.Request($"Request {f}-{i}", sp));
            }
            big.Items.Add(Node.Folder($"Folder {f}", items));
        }
        var sw = Stopwatch.StartNew();
        var bigPage = CollectionDocs.Html(big);
        var secs = sw.Elapsed.TotalSeconds;
        var mb = Encoding.UTF8.GetByteCount(bigPage) / 1048576.0;
        Console.WriteLine(FormattableString.Invariant($"  docs for 12 000 requests: {secs:0.00} s, {mb:0.0} MB"));
        Check(secs < 12 && mb < 90, $"docs: big collection in reasonable time and size ({secs:0.00} s, {mb:0.0} MB)");
    }
}
