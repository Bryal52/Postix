using System.Net;
using System.Net.Sockets;
using System.Text;

namespace Postix.Core;

/// Fixes from the 1.2 security review; the same cases as the Mac's SecurityTests2.
public static partial class SelfTest
{
    static async Task SecurityReview12Tests()
    {
        // 1. Offline: a local server can't send us out with a redirect (every hop is checked).
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var port = ((IPEndPoint)listener.LocalEndpoint).Port;
        var serving = Task.Run(async () =>
        {
            while (true)
            {
                TcpClient c;
                try { c = await listener.AcceptTcpClientAsync(); } catch { return; }
                _ = Task.Run(async () =>
                {
                    using var _c = c;
                    var st = c.GetStream();
                    var buf = new byte[4096];
                    try
                    {
                        await st.ReadAsync(buf);
                        await st.WriteAsync(Encoding.ASCII.GetBytes("HTTP/1.1 302 Found\r\nLocation: http://exfil.postix-review.invalid/steal?token=abc\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"));
                    }
                    catch { }
                });
            }
        });
        var wasOnline = NetworkMode.IsOnline;
        NetworkMode.IsOnline = false;
        string r;
        try { r = "status " + (await Http.Send(new ResolvedRequest { Method = "GET", Url = new Uri($"http://127.0.0.1:{port}/start"), FollowRedirects = true, TimeoutMs = 5000 }, default)).Status; }
        catch (SendException e) { r = e.Message; }
        finally { NetworkMode.IsOnline = wasOnline; listener.Stop(); }
        Check(NetworkMode.IsOfflineBlock(r) && r.Contains("exfil.postix-review.invalid"), "review: Offline blocks a redirect to the internet: " + r);

        // 2. Mock server: only local Host names (DNS rebinding).
        Check(MockServer.LocalHost("127.0.0.1:4010") && MockServer.LocalHost("localhost") && MockServer.LocalHost("[::1]:4010") && MockServer.LocalHost(null),
            "review: mock accepts local Host names");
        Check(!MockServer.LocalHost("evil.example:4010") && !MockServer.LocalHost("127.0.0.1.evil.example") && !MockServer.LocalHost(""),
            "review: mock refuses other Host names");
        using (var mock = new MockServer(SampleExampleCollection()))
        {
            var mp = MockServer.FreePort(4100);
            try
            {
                mock.Start(mp);
                var raw = RawExchange(mp, "GET /users/me HTTP/1.1\r\nHost: evil.example:4100\r\n\r\n");
                Check(raw.StartsWith("HTTP/1.1 421"), "review: mock answers 421 to a rebinding Host: " + raw.Split("\r\n")[0]);
            }
            catch (Exception e) { Check(false, "review: mock started: " + e.Message); }
        }

        // 3. Cookie jar: no supercookies.
        var jar = new CookieJar();
        jar.Store([new Header("Set-Cookie", "tld=1; Domain=.com; Path=/"), new Header("Set-Cookie", "psl=1; Domain=co.uk; Path=/"),
            new Header("Set-Cookie", "ok=1; Domain=bank.co.uk; Path=/")], new Uri("https://api.bank.co.uk/x"));
        var names = jar.All().Select(c => c.Name).OrderBy(n => n).ToList();
        Check(!names.Contains("tld") && !names.Contains("psl") && names.Contains("ok"), "review: Domain=com / co.uk cookies refused: " + string.Join(",", names));

        // 4. YAML aliases and OpenAPI fan-out ("billion laughs") don't hang the import.
        var y = new StringBuilder("a: &a [x, x, x, x, x, x, x, x, x, x]\n");
        var prev = "a";
        foreach (var n in new[] { "b", "c", "d", "e", "f", "g", "h", "i" })
        {
            y.Append($"{n}: &{n} [" + string.Join(", ", Enumerable.Repeat("*" + prev, 10)) + "]\n");
            prev = n;
        }
        var t0 = DateTime.UtcNow;
        string? yamlError = null;
        try { Yaml.Parse(y.ToString()); } catch (Yaml.ParseException e) { yamlError = e.Message; }
        Check(DateTime.UtcNow - t0 < TimeSpan.FromSeconds(2) && yamlError != null, $"review: nested YAML aliases refused quickly ({(DateTime.UtcNow - t0).TotalMilliseconds:0} ms): {yamlError}");

        var props = "{\"type\":\"object\",\"properties\":{" + string.Join(",", Enumerable.Range(0, 10).Select(i => $"\"p{i}\":{{\"$ref\":\"#/components/schemas/L1\"}}")) + "}}";
        var schemas = new List<string>();
        for (int lvl = 1; lvl <= 7; lvl++)
        {
            var next = lvl < 7 ? $"{{\"$ref\":\"#/components/schemas/L{lvl + 1}\"}}" : "{\"type\":\"string\"}";
            schemas.Add($"\"L{lvl}\":{{\"type\":\"object\",\"properties\":{{" + string.Join(",", Enumerable.Range(0, 10).Select(i => $"\"p{i}\":{next}")) + "}}");
        }
        var spec = "{\"openapi\":\"3.0.0\",\"info\":{\"title\":\"Fan\",\"version\":\"1\"},\"paths\":{\"/x\":{\"post\":{\"requestBody\":{\"content\":{\"application/json\":{\"schema\":" + props
            + "}}},\"responses\":{\"200\":{\"description\":\"ok\"}}}}},\"components\":{\"schemas\":{" + string.Join(",", schemas) + "}}}";
        var t1 = DateTime.UtcNow;
        ForeignImport.Result? imported = null;
        try { imported = ForeignImport.Import(spec); } catch { }
        Check(imported != null && DateTime.UtcNow - t1 < TimeSpan.FromSeconds(3), $"review: a fanned-out OpenAPI schema imports quickly ({(DateTime.UtcNow - t1).TotalMilliseconds:0} ms)");

        // 5. gRPC limits.
        Check(Postix.Core.Grpc.GrpcCall.MaxMessage == 64u << 20 && Postix.Core.Grpc.GrpcCall.MaxTotal == 256L << 20, "review: gRPC message and call limits");

        // 6. Visualizer: Offline page can't reach the network; Online: https only.
        NetworkMode.IsOnline = false;
        var off = Postix.UI.VisualizerPane.Guarded("<html><head></head><body></body></html>");
        NetworkMode.IsOnline = true;
        var on = Postix.UI.VisualizerPane.Guarded("<html><head></head><body></body></html>");
        NetworkMode.IsOnline = wasOnline;
        Check(off.StartsWith("<html><head><meta http-equiv=\"Content-Security-Policy\"") && off.Contains("connect-src 'none'") && !off.Contains("https:"),
            "review: Offline visualizer page may not load or send anything");
        Check(on.Contains("connect-src https:") && on.Contains("form-action 'none'"), "review: Online visualizer page may load https resources only");
        Check(Postix.UI.VisualizerPane.Guarded("<p>no head</p>").StartsWith("<meta http-equiv=\"Content-Security-Policy\""), "review: a page without <head> still gets the policy first");
        // Import says when requests don't check the server's certificate.
        {
            var http = new RequestSpec(); http.Settings.VerifySsl = false;
            var grpc = new RequestSpec { Grpc = new Postix.Core.Grpc.GrpcSpec { Insecure = true } };
            var c = new RequestCollection { Name = "c" };
            c.Items.Add(Node.Request("r", http)); c.Items.Add(Node.Request("g", grpc));
            var note = Postman.Notes(c) ?? "";
            Check(note.Contains("2 request(s) that don't check the server's certificate"), "review: import warns about unchecked certificates: " + note);
        }
    }
}
