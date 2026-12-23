using Avalonia.VisualTree;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Interactivity;
using Avalonia.Threading;
using Postix.Core;

namespace Postix.UI;

/// `Postix --ui-check <dir>`: builds the real window without a screen (Avalonia headless), uses it the way a person
/// does, checks the result and saves a picture of each screen. Never touches the user's data.
public static partial class UiCheck
{
    static int passed, failed;

    static void Expect(bool ok, string what)
    {
        if (ok) passed++; else { failed++; Console.WriteLine("FAIL " + what); }
    }

    static void Pump(int frames = 3)
    {
        for (int i = 0; i < frames; i++)
        {
            Dispatcher.UIThread.RunJobs();
            AvaloniaHeadlessPlatform.ForceRenderTimerTick();
        }
    }

    static void Shot(Window w, string dir, string name)
    {
        Pump(4);
        // "using": without it the collector may free the picture while it is still being written.
        using var frame = w.CaptureRenderedFrame();
        frame?.Save(Path.Combine(dir, name + ".png"));
    }

    static (Workspace ws, RequestCollection c, Node pay) Sample()
    {
        var pay = Node.Request("Payment", Curl.Parse("curl '{{base}}/pay?id=7' -H 'Authorization: Bearer {{token}}' --data-raw '{\"sum\":500}'").Spec,
            new Scripts { Post = "pm.test('200', () => pm.response.to.have.status(200));" });
        var token = Node.Request("Token", Curl.Parse("curl -X POST '{{base}}/token'").Spec);
        var folder = Node.Folder("Payments", new[] { token, pay });
        var c = new RequestCollection { Name = "Bank", Variables = { new KV("v", "1") }, Items = { folder, Node.Request("Status", new RequestSpec { Url = "{{base}}/status" }) } };
        var env = new RequestEnvironment { Name = "Dev", Values = { new("base", "https://api.test"), new("token", "old", EnvValueType.secret) } };
        var ws = new Workspace();
        ws.Collections.Add(c); ws.Collections.Add(new RequestCollection { Name = "Other" });
        ws.Environments.Add(env);
        ws.ActiveEnvironmentId = env.Id;
        return (ws, c, pay);
    }

    static Execution FakeResponse(double ms) => new()
    {
        Sent = new() { Method = "POST", Url = "https://api.test/pay?id=7" },
        Response = new HttpResult
        {
            Status = 200, Reason = "OK", DurationMs = ms, ReceivedAt = new DateTime(2026, 12, 11, 14, 32, 7),
            Headers = { new("Content-Type", "application/json"), new("Set-Cookie", "sid=s1; Path=/") },
            Body = System.Text.Encoding.UTF8.GetBytes("{\"status\":\"ok\",\"id\":42,\"paid\":true,\"items\":[1,2.5,null]}"),
        },
        Tests = { new TestResult { Name = "200", Passed = true } },
        Logs = { "paid" },
    };

    public static int Run(string dir)
    {
        Directory.CreateDirectory(dir);
        BugReportWindow.OpenBrowser = false;
        AppBuilder.Configure<App>().UseSkia().UseHeadless(new AvaloniaHeadlessPlatformOptions { UseHeadlessDrawing = false }).WithInterFont().SetupWithoutStarting();
        if (Environment.GetEnvironmentVariable("POSTIX_UI_CHECK") == "stress")   // only the stress timings
        {
            StressChecks(dir);
            Console.WriteLine($"ui-check: {passed} passed, {failed} failed");
            return failed == 0 ? 0 : 1;
        }
        if (Environment.GetEnvironmentVariable("POSTIX_UI_CHECK") == "flags")   // only the feature switches
        {
            FeatureFlagChecks(dir);
            Console.WriteLine($"ui-check: {passed} passed, {failed} failed");
            return failed == 0 ? 0 : 1;
        }
        if (Environment.GetEnvironmentVariable("POSTIX_UI_CHECK") == "grpc")   // only the gRPC section
        {
            GrpcChecks(dir);
            Console.WriteLine($"ui-check: {passed} passed, {failed} failed");
            return failed == 0 ? 0 : 1;
        }

        foreach (var theme in new[] { "Light", "Dark" })
        {
            App.ApplyTheme(theme);
            var (ws, c, pay) = Sample();
            var s = new AppState(Path.Combine(Path.GetTempPath(), "postix-ui-check-" + Guid.NewGuid().ToString("N")), persist: false);
            s.LoadPreview(ws, Array.Empty<Tab>());
            s.OpenRequest(c, pay);
            s.Selected!.Execution = FakeResponse(350);
            var w = new MainWindow(s) { Width = 1280, Height = 820 };
            w.Show();
            Pump(6);
            Shot(w, dir, $"01-main-{theme.ToLowerInvariant()}");

            // Lock: nothing of the workspace is drawn while locked; Windows Hello is faked here
            {
                // Settings → Features: all off; the switches show the lock button and change the settings
                Expect(!s.Settings.EncryptFiles && !s.Settings.PasswordExport && !s.Settings.AppLockFeature, "features: all off by default");
                var fw = new FeaturesWindow(s, w);
                fw.Show(); Pump(6);
                Shot(fw, dir, $"10-features-{theme.ToLowerInvariant()}");
                Expect(fw.Switches.Count >= 3 && fw.Switches.Take(3).All(x => x.IsChecked == false), $"features: the three security switches, all off ({theme})");
                fw.Switches[1].IsChecked = true; fw.Switches[2].IsChecked = true; Pump(2);
                Expect(s.Settings.PasswordExport && s.Settings.AppLockFeature, "features: switches change the settings");
                Expect(w.GetVisualDescendants().OfType<Button>().Any(b => ToolTip.GetTip(b) as string == "Lock Postix with " + WindowsHello.Name && b.IsEffectivelyVisible), "features: lock button shown once the lock is on");
                fw.Switches[1].IsChecked = false; Pump(1);
                fw.Close(); Pump(2);

                bool allow = false;
                WindowsHello.Authenticate = (_, _) => Task.FromResult<(bool, string?)>(allow ? (true, null) : (false, "Windows Hello: test refusal"));
                IEnumerable<string> Texts() => w.GetVisualDescendants().OfType<TextBlock>().Where(t => t.IsEffectivelyVisible).Select(t => t.Text ?? "");
                T Await<T>(Task<T> t) { while (!t.IsCompleted) Pump(1); return t.Result; }
                void AwaitTask(Task t) { while (!t.IsCompleted) Pump(1); }
                AwaitTask(w.SetLock(true));
                Expect(!s.Settings.AppLock, "lock: not turned on when Windows Hello refuses");
                allow = true;
                AwaitTask(w.SetLock(true));
                Expect(s.Settings.AppLock, "lock: turned on after Windows Hello");
                allow = false;
                w.Lock(); Pump(4);
                AwaitTask(w.Unlock()); Pump(2);
                Shot(w, dir, $"09-locked-{theme.ToLowerInvariant()}");
                Expect(w.IsLocked && Texts().Contains("Postix is locked") && !Texts().Any(t => t.Contains("Bank") || t.Contains("pay")), $"lock: no collection or request drawn ({theme})");
                Expect(Texts().Contains("Windows Hello: test refusal"), "lock: a refusal is shown and it stays locked");
                allow = true;
                AwaitTask(w.Unlock()); Pump(3);
                Expect(!w.IsLocked && Texts().Any(t => t.Contains("Bank")), "lock: unlocked, the workspace is back");
                AwaitTask(w.SetLock(false));
                Expect(!s.Settings.AppLock, "lock: turned off");
                s.Settings.AppLockFeature = false; w.RefreshFeatures(); Pump(1);

                if (theme == "Light")
                {
                    var keep = Dialogs.AskPassword;
                    var json = Postman.ExportCollection(new RequestCollection { Name = "Locked Coll" });
                    var locked = PasswordFile.Lock(System.Text.Encoding.UTF8.GetBytes(json), "long enough 1", 20_000);
                    Dialogs.AskPassword = (_, _, _, _) => Task.FromResult<string?>("wrong password!");
                    Expect(Await(w.ImportText(locked)).Contains(PasswordFile.WrongPassword), "locked import: wrong password message");
                    Dialogs.AskPassword = (_, _, _, _) => Task.FromResult<string?>(null);
                    Expect(Await(w.ImportText(locked)).Contains("no password"), "locked import: cancelled");
                    Dialogs.AskPassword = (_, _, _, _) => Task.FromResult<string?>("long enough 1");
                    var n = s.Workspace.Collections.Count;
                    Await(w.ImportText(locked));
                    Expect(s.Workspace.Collections.Count == n + 1 && s.Workspace.Collections.Last().Name == "Locked Coll", "locked import: opens with the password");
                    s.Workspace.Collections.RemoveAt(s.Workspace.Collections.Count - 1);
                    Dialogs.AskPassword = keep;
                }
            }
            Expect(w.Bug.HintVisible, $"first launch: the bug hint is shown ({theme})");
            var rv = w.CurrentRequestView;
            Expect(rv?.Response.Arrival?.Text == "14:32:07", $"arrival time shown ({theme}): {rv?.Response.Arrival?.Text}");
            Expect(rv?.Response.Duration?.Text == "350 ms", $"duration shown ({theme})");

            if (theme == "Light")
            {
                // Clicking the bug opens the report and hides the hint for good
                w.Bug.Button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                Pump(6);
                Expect(s.Settings.BugHintSeen && !w.Bug.HintVisible, "the hint is gone after the first click");
                var report = w.LastBugReport;
                Expect(report != null, "the bug button opens the report");
                if (report != null)
                {
                    report.What.Text = "Send hangs\nwith a big body";
                    Pump(3);
                    Shot(report, dir, "02-bug-report");
                    report.Send();
                    Pump(3);
                    Expect(report.OpenedUrl?.StartsWith("https://github.com/Bryal52/Postix/issues/new?title=Send%20hangs") == true, "the report opens a prefilled GitHub issue");
                }
                Shot(w, dir, "03-bug-quiet");

                // Pasting a curl command into the URL fills the request
                s.NewTab();
                Pump(3);
                var url = w.CurrentRequestView!.UrlBox;
                url.Text = "curl -X PUT 'https://x.io/a?b=1' -H 'X-A: 1' --data-raw '{\"a\":1}'";
                Pump(3);
                var t = s.Selected!;
                Expect(t.Spec.Method == "PUT" && t.Spec.Url == "https://x.io/a?b=1" && t.Spec.Headers.Count == 1 && t.Spec.Body.Raw.Contains("\"a\": 1"), "curl pasted into the URL fills the request");
                Expect(url.Text == "https://x.io/a?b=1", "the URL box shows the URL after a curl paste");
                Expect(t.Unsaved && w.GetVisualDescendants().OfType<TextBlock>().Any(x => x.Text == "*" + t.Title), "an unsaved request shows * before its name in the tab");
                Expect(Query.Build("https://x.io/a?b=1", new() { new("b", "2"), new("q", "{{v}}") }) == "https://x.io/a?b=2&q={{v}}", "params rebuild the URL, keeping {{vars}}");
                Shot(w, dir, "04-curl-pasted");

                // Right-click: "Add variable" on an undefined {{name}}, "Set as Variable…" on a selection
                {
                    var keepAsk = Dialogs.AskVariable;
                    (string name, string value, List<string> targets)? asked = null;
                    Dialogs.AskVariable = (_, _, name, value, targets) =>
                    {
                        asked = (name, value, targets.Select(x => x.Title).ToList());
                        return Task.FromResult<(string, string, AppState.VariableTarget)?>((name.Length == 0 ? "nope" : name, value.Length == 0 ? "42" : value, targets[0]));
                    };
                    url.Text = "{{base}}/pay?id={{nope}}&amount=100000";
                    Pump(3);
                    var presenter = url.FindDescendantOfType<Avalonia.Controls.Presenters.TextPresenter>()!;
                    Point? onNope = null;
                    for (double x = 0; x < presenter.Bounds.Width; x += 2)
                        if (VariableHover.NameAt(url, new Point(x, presenter.Bounds.Height / 2)) == "nope") { onNope = new Point(x, presenter.Bounds.Height / 2); break; }
                    url.SelectionStart = url.SelectionEnd = 0;
                    var m1 = onNope == null ? null : VariableHover.ContextMenu(url, onNope);
                    Expect(m1?.Items.OfType<MenuItem>().First().Header as string == "Add variable \u201cnope\u201d…", $"right-click on an undefined variable offers Add variable ({theme})");
                    Expect(VariableHover.ContextMenu(url, new Point(1, presenter.Bounds.Height / 2)) == null, "right-click on a defined variable keeps the usual menu");
                    T Await<T>(Task<T> task) { while (!task.IsCompleted) Pump(1); return task.Result; }
                    void AwaitTask(Task task) { while (!task.IsCompleted) Pump(1); }
                    AwaitTask(w.AddUndefinedVariable("nope"));
                    Expect(asked?.name == "nope" && asked?.targets.First() == "Environment · Dev" && asked?.targets.Last() == "Globals", "add variable: name given, targets listed");
                    Expect(s.VariableInfo("nope", s.Selected) is { Value: "42", Scope: "Environment · Dev" }, "add variable: saved in the environment");
                    var start = url.Text!.IndexOf("100000", StringComparison.Ordinal);
                    url.SelectionStart = start; url.SelectionEnd = start + 6;
                    var m2 = VariableHover.ContextMenu(url, null);
                    Expect(m2?.Items.OfType<MenuItem>().First().Header as string == "Set as Variable…", "right-click on a selection offers Set as Variable…");
                    AwaitTask(w.SetAsVariable(url, start, 6)); Pump(3);
                    Expect(asked?.name == "amount" && asked?.value == "100000", $"set as variable: name from the query, value from the selection ({asked?.name}={asked?.value})");
                    Expect(url.Text!.EndsWith("amount={{amount}}") && s.Selected!.Spec.Url.EndsWith("amount={{amount}}") && s.VariableInfo("amount", s.Selected).Value == "100000",
                           $"set as variable: selection replaced by {{{{amount}}}} ({url.Text})");
                    Dialogs.AskVariable = keepAsk;
                }

                // OAuth 2.0 / Digest / AWS fields, Generate Code, XML response, OpenAPI import
                {
                    T Wait<T>(Task<T> task) { while (!task.IsCompleted) Pump(1); return task.Result; }
                    s.NewTab(); Pump(3);
                    var ot = s.Selected!;
                    ot.Name = "Orders"; ot.Spec.Url = "https://api.test/orders";
                    w.CurrentRequestView!.UrlBox.Text = ot.Spec.Url;
                    ot.Spec.Auth = new Auth { Type = AuthType.oauth2, OAuthGrant = OAuthGrant.clientCredentials, OAuthTokenUrl = "https://id.test/oauth/token", OAuthClientId = "postix-demo", OAuthClientSecret = "demo-secret", OAuthScope = "orders:read" };
                    OAuthTokenStore.Shared = new OAuthTokenStore();
                    OAuthTokenStore.Shared.Set(OAuth2.TokenKey(s.ResolvedAuth(ot)), new OAuthToken { AccessToken = "demo-token", RefreshToken = "r", ExpiresAt = DateTime.UtcNow.AddMinutes(55) });
                    var orv = w.CurrentRequestView!;
                    w.CurrentRequestView!.ShowSection("Authorization"); Pump(4);
                    var texts = w.GetVisualDescendants().OfType<TextBlock>().Select(x => x.Text ?? "").ToList();
                    Expect(texts.Any(x => x.StartsWith("Token ready") && x.Contains("can renew")), $"OAuth 2.0: token status shown ({theme})");
                    Expect(w.GetVisualDescendants().OfType<Button>().Any(b => b.Name == "oauthGet"), "OAuth 2.0: Get New Access Token button");
                    Shot(w, dir, "11-oauth2-light");
                    App.ApplyTheme("Dark"); Pump(4); Shot(w, dir, "11-oauth2-dark"); App.ApplyTheme(theme); Pump(2);
                    ot.Spec.Auth.Type = AuthType.digest; w.CurrentRequestView!.ShowSection("Authorization"); Pump(3);
                    Expect(w.GetVisualDescendants().OfType<TextBlock>().Any(x => x.Text?.Contains("401 challenge") == true), "Digest fields shown");
                    ot.Spec.Auth.Type = AuthType.awsv4; w.CurrentRequestView!.ShowSection("Authorization"); Pump(3);
                    Expect(w.GetVisualDescendants().OfType<TextBlock>().Any(x => x.Text == "Service Name"), "AWS Signature fields shown");
                    ot.Spec.Auth.Type = AuthType.oauth2;
                    Expect(w.GetVisualDescendants().OfType<Button>().Any(b => b.Name == "generateCode"), "Generate Code button");
                    var cw = new CodeWindow(s, ot) { Width = 900, Height = 560 };
                    cw.Show(); Pump(3);
                    cw.Languages.SelectedIndex = Array.IndexOf(Enum.GetValues<SnippetLanguage>(), SnippetLanguage.javaOkHttp); Pump(3);
                    Expect(cw.Output.Text?.Contains("new OkHttpClient()") == true && cw.Output.Text.Contains("Bearer demo-token"), "Generate Code: OkHttp with the current OAuth token");
                    Shot(cw, dir, "12-code-light");
                    App.ApplyTheme("Dark"); Pump(4); Shot(cw, dir, "12-code-dark"); App.ApplyTheme(theme); Pump(2);
                    cw.Close(); Pump(2);
                    ot.Execution = new Execution
                    {
                        Sent = new() { Method = "GET", Url = "https://api.test/orders" },
                        Response = new HttpResult { Status = 200, Reason = "OK", DurationMs = 120, Headers = { new("Content-Type", "application/xml") }, Body = System.Text.Encoding.UTF8.GetBytes("<orders><order id=\"1\"><sum>500</sum></order></orders>") },
                    };
                    ot.ResponseSection = "Body"; ot.Pretty = true;
                    s.Changed(ot); Pump(4);
                    Expect(w.GetVisualDescendants().OfType<TextBlock>().Any(x => (x.Text ?? x.Inlines?.Count.ToString() ?? "").Contains("\n  <order id=\"1\">")
                        || x is SelectableTextBlock st && (st.Inlines?.Select(i => (i as Avalonia.Controls.Documents.Run)?.Text).Aggregate("", (a, b) => a + b) ?? "").Contains("\n  <order id=\"1\">")), "XML response is shown pretty");
                    var msg = Wait(w.ImportText("openapi: 3.0.0\ninfo:\n  title: Mini\npaths:\n  /ping:\n    get:\n      summary: Ping\n"));
                    Expect(msg.StartsWith("Imported OpenAPI \"Mini\": 1 request") && s.Workspace.Collections.Any(x => x.Name == "Mini"), "OpenAPI YAML import: " + msg);
                }

                // Other screens render
                s.OpenSpecial(TabKind.Environment, ws.Environments[0].Id, "Dev"); Pump(3); Shot(w, dir, "05-environment");
                s.OpenSpecial(TabKind.Collection, c.Id, "Bank"); Pump(3); Shot(w, dir, "06-collection");
                s.OpenSpecial(TabKind.Runner, c.Id, "Run · Bank"); Pump(3); Shot(w, dir, "07-runner");
                w.SidebarMode = "History"; Pump(2);
                w.SidebarMode = "Environments"; Pump(2); Shot(w, dir, "08-sidebar-environments");
                Expect(s.Tabs.Count >= 5, "tabs opened for each screen");
                s.Close(s.Selected!); Pump(2);
                Expect(s.Selected?.Kind == TabKind.Collection, "closing a tab selects its neighbour");
            }
            w.Close();
            Pump(2);
        }

        SearchChecks(dir);
        CompareChecks(dir);
        ExampleChecks(dir);
        FeatureFlagChecks(dir);
        DocsChecks(dir);
        VisualizerChecks(dir);
        NetworkChecks(dir);
        NetworkModeChecks(dir);
        NewTabChecks(dir);
        AuthDataChecks(dir);
        GrpcChecks(dir);

        // The longer, the redder
        foreach (var dark in new[] { false, true })
        {
            var times = new[] { 50.0, 120, 300, 400, 600, 900, 1200, 2000, 2500, 5000 };
            var warmth = times.Select(ms => { var col = Kit.DurationColor(ms, dark); return col.R - col.G; }).ToList();
            Expect(warmth.Zip(warmth.Skip(1)).All(p => p.First <= p.Second + 1), $"duration colour gets redder with time ({(dark ? "dark" : "light")})");
            var a = Kit.DurationColor(300, dark); var b = Kit.DurationColor(400, dark);
            Expect(Math.Abs(a.R - b.R) + Math.Abs(a.G - b.G) > 12, "300 ms and 400 ms look different");
        }
        Expect(Kit.DurationText(312) == "312 ms" && Kit.DurationText(12_400) == "12.4 s", "duration text");

        Console.WriteLine($"ui-check: {passed} passed, {failed} failed");
        return failed == 0 ? 0 : 1;
    }
}
