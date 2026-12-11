using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Interactivity;
using Avalonia.Threading;
using Postix.Core;

namespace Postix.UI;

/// `Postix --ui-check <dir>`: builds the real window without a screen (Avalonia headless), uses it the way a person
/// does, checks the result and saves a picture of each screen. Never touches the user's data.
public static class UiCheck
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
        var frame = w.CaptureRenderedFrame();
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
                Expect(Query.Build("https://x.io/a?b=1", new() { new("b", "2"), new("q", "{{v}}") }) == "https://x.io/a?b=2&q={{v}}", "params rebuild the URL, keeping {{vars}}");
                Shot(w, dir, "04-curl-pasted");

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
