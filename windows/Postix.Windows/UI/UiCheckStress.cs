using System.Diagnostics;
using System.Reflection;
using Avalonia.Controls;
using Avalonia.VisualTree;
using Postix.Core;
using Postix.Core.Grpc;

namespace Postix.UI;

/// Stress: lots of tabs and data. Nothing takes long to draw. `POSTIX_UI_CHECK=stress` runs only this.
public static partial class UiCheck
{
    static void Timed(string what, double limitMs, Action run)
    {
        var sw = Stopwatch.StartNew();
        run();
        var ms = sw.Elapsed.TotalMilliseconds;
        Console.WriteLine($"  {what}: {ms:0} ms");
        Expect(ms < limitMs, $"stress: {what} in {ms:0} ms (limit {limitMs:0})");
    }

    static Node StressRequest(int i) => Node.Request($"Request {i} with a really long descriptive name for the sidebar",
        Curl.Parse($"curl -X POST 'https://api.test/v1/items/{i}?expand=all' -H 'A: {i}' --data-raw '{{\"n\":{i}}}'").Spec);

    public static void StressChecks(string dir)
    {
        App.ApplyTheme("Light");
        // 30 collections: the first has 400 requests in 20 folders
        var ws = new Workspace();
        var huge = new RequestCollection { Name = "Huge Collection" };
        for (int f = 0; f < 20; f++) huge.Items.Add(Node.Folder($"Folder {f}", Enumerable.Range(0, 20).Select(i => StressRequest(f * 20 + i)).ToArray()));
        ws.Collections.Add(huge);
        for (int c = 1; c < 30; c++) ws.Collections.Add(new RequestCollection { Name = $"Collection {c}", Items = { StressRequest(c) } });
        var env = new RequestEnvironment { Name = "Big Env" };
        for (int i = 0; i < 500; i++) env.Values.Add(new($"var_{i}", string.Concat(Enumerable.Repeat($"v{i}-", 20))));
        env.Values[3].Type = EnvValueType.secret;
        ws.Environments.Add(env);
        ws.ActiveEnvironmentId = env.Id;
        for (int i = 0; i < 200; i++) ws.Globals.Add(new($"g_{i}", i.ToString()));

        var tabs = Enumerable.Range(0, 120).Select(i => new Tab { Name = $"Tab number {i}", Spec = Curl.Parse($"curl 'https://api.test/t/{i}'").Spec }).ToList();
        var s = new AppState(Path.Combine(Path.GetTempPath(), "postix-ui-stress-" + Guid.NewGuid().ToString("N")), persist: false);
        s.LoadPreview(ws, tabs);
        // History of 2000 sent requests with bodies
        var history = Enumerable.Range(0, 2000).Select(i => new HistoryItem
        {
            Name = $"H{i}", Spec = Curl.Parse($"curl 'https://api.test/h/{i}'").Spec,
            Execution = new Execution
            {
                Sent = new() { Method = "GET", Url = $"https://api.test/h/{i}" },
                Response = new HttpResult { Status = 200, Reason = "OK", DurationMs = 12, Body = System.Text.Encoding.UTF8.GetBytes(string.Concat(Enumerable.Repeat($"{{\"id\":{i}}}", 200))) },
            },
        }).ToList();
        typeof(AppState).GetProperty("History")!.SetValue(s, history);

        MainWindow w = null!;
        Timed("open a window with 120 tabs", 3000, () => { w = new MainWindow(s) { Width = 1280, Height = 820 }; w.Show(); Pump(3); });
        Timed("switch to the first tab", 800, () => { s.Select(s.Tabs[0]); Pump(2); });
        Timed("switch to the last tab", 800, () => { s.Select(s.Tabs[119]); Pump(2); });
        Timed("add a tab (Ctrl+T) at 120 tabs", 800, () => { s.NewTab(); Pump(2); });

        // A long URL with 400 params
        var longUrl = "https://api.test/search?" + string.Join("&", Enumerable.Range(0, 400).Select(i => $"p{i}=value{i}"));
        Timed("a 5000-character URL with 400 params", 1500, () => { var t = s.NewTab(Curl.Parse($"curl '{longUrl}'").Spec); Pump(3); });

        // 5 MB JSON response, then a keystroke with it open
        var big = "[" + string.Join(",", Enumerable.Range(0, 60_000).Select(i => $"{{\"id\":{i},\"name\":\"item {i}\",\"tags\":[\"a\",\"b\"],\"ok\":true}}")) + "]";
        var rt = s.NewTab(Curl.Parse("curl 'https://api.test/big'").Spec);
        Pump(2);
        Timed($"draw a {big.Length / 1_000_000.0:0.0} MB JSON response", 2500, () =>
        {
            rt.Execution = new Execution
            {
                Sent = new() { Method = "GET", Url = "https://api.test/big" },
                Response = new HttpResult { Status = 200, Reason = "OK", DurationMs = 300, Headers = { new("Content-Type", "application/json") }, Body = System.Text.Encoding.UTF8.GetBytes(big) },
            };
            s.Changed(rt); s.Select(rt); Pump(3);
        });
        Timed("redraw after a keystroke with that response open", 300, () =>
        {
            if (w.CurrentRequestView?.UrlBox is { } box) box.Text += "x";
            Pump(2);
        });

        // Sidebar: open the huge collection and its folders; history; environment
        var expanded = (HashSet<Guid>)typeof(MainWindow).GetField("expanded", BindingFlags.NonPublic | BindingFlags.Instance)!.GetValue(w)!;
        Timed("sidebar with 30 collections / 400 requests open", 1500, () =>
        {
            expanded.Add(huge.Id);
            foreach (var f in huge.Items) expanded.Add(f.Id);
            s.WorkspaceEdited(); Pump(3);
        });
        Timed("select a request with the big tree open", 800, () => { s.OpenRequest(huge, huge.Items[0].Items[0]); Pump(2); });
        Timed("environment with 500 variables", 1500, () => { s.OpenSpecial(TabKind.Environment, env.Id, env.Name); Pump(3); });
        Shot(w, dir, "90-stress");

        // Core work behind the UI
        var many = new Workspace();
        for (int c = 0; c < 30; c++)
        {
            var col = new RequestCollection { Name = $"C{c}" };
            for (int i = 0; i < 400; i++) col.Items.Add(Node.Request($"Request {c}-{i}", new RequestSpec { Url = $"https://api.example/v{c}/items/{i}", Body = new Body { Mode = BodyMode.raw, Raw = string.Concat(Enumerable.Repeat($"{{\"k\":{i}}}", 50)) } }));
            many.Collections.Add(col);
        }
        Timed("search over 12 000 requests + 2000 history bodies", 1500, () => Search.Run("zzz-not-there", many, history));
        var docsColl = new RequestCollection { Name = "Docs" };
        foreach (var col in many.Collections) docsColl.Items.Add(Node.Folder(col.Name, col.Items.ToArray()));
        Timed("docs page for 12 000 requests", 3000, () => CollectionDocs.Html(docsColl));

        // gRPC: a 1 MB reply decoded and shown
        var schema = ProtoParser.Load("payments.proto", GrpcStressProto);
        var codec = new ProtoJson(schema);
        var reply = "{\"id\":\"T\",\"status\":\"" + new string('x', 1_000_000) + "\"}";
        var bin = codec.Encode(reply, "postix.test.TransferReply");
        string json = "";
        Timed("decode a 1 MB gRPC message", 800, () => json = codec.Decode(bin, "postix.test.TransferReply"));
        var gt = s.NewTab(new RequestSpec { Method = "GRPC", Grpc = new GrpcSpec { Url = "localhost:1", Method = "postix.test.Payments/Transfer" } });
        var gs = GrpcSession.For(gt.Id);
        gs.Schema = schema;
        Pump(2);
        Timed("show a 1 MB gRPC message", 2000, () =>
        {
            gs.Exchange = new GrpcExchange { Method = "postix.test.Payments/Transfer", StatusCode = 0, DurationMs = 5, Items = { new GrpcExchange.Item(false, json, bin.Length) } };
            s.Select(s.Tabs[0]); s.Select(gt); Pump(3);
        });
        w.Close();
        Pump(2);
    }

    const string GrpcStressProto = """
        syntax = "proto3";
        package postix.test;
        service Payments { rpc Transfer (TransferRequest) returns (TransferReply); }
        message TransferRequest { string from_card = 1; }
        message TransferReply { string id = 1; string status = 2; }
        """;
}
