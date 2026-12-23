using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using Postix.Core;

namespace Postix.UI;

public static partial class UiCheck
{
    /// Save as Example → it shows under its request → opens read-only → the collection's mock server answers with it.
    static void ExampleChecks(string dir)
    {
        foreach (var theme in new[] { "Light", "Dark" })
        {
            var (s, w, c, pay) = FeatureWindow(theme);
            s.OpenRequest(c, pay);
            var t = s.Selected!;
            Expect(s.ExampleBlocker(t) == "No response yet", "examples: nothing to save before Send");
            t.Execution = new Execution
            {
                Sent = new() { Method = "POST", Url = "https://api.test/pay?id=7" },
                Response = new HttpResult { Status = 201, Reason = "Created", DurationMs = 33, Headers = { new("Content-Type", "application/json"), new("X-Mock-Test", "yes") }, Body = System.Text.Encoding.UTF8.GetBytes("{\"id\":42,\"status\":\"created\"}") },
            };
            s.Changed(t); Pump(3);
            var keep = Dialogs.AskAnswer;
            string? asked = null;
            Dialogs.AskAnswer = (title, initial) => { asked = initial; return ""; };
            var task = w.SaveAsExample(t);
            while (!task.IsCompleted) Pump(1);
            Dialogs.AskAnswer = keep;
            var ex = s.Examples(pay.Id);
            Expect(asked == "201 Created" && ex.Count == 1 && ex[0].Name == "201 Created" && ex[0].Request.Url == pay.Spec!.Url, $"examples: saved under the request with the default name ({theme})");
            Pump(3);
            Expect(Texts(w).Contains("201 Created"), "examples: shown under the request in the sidebar");
            var free = s.NewTab(pay.Spec!.Copy());
            free.Execution = t.Execution;
            Expect(s.ExampleBlocker(free) == "Save the request first", "examples: an unsaved tab is told to save first");
            Expect(s.CompareSources(t).Any(x => x.Id == "e-" + ex[0].Id && x.Response.Status == 201), "examples: Compare offers the example");

            s.OpenExample(ex[0].Id); Pump(4);
            Expect(s.Selected?.Kind == TabKind.Example && Texts(w).Contains("Read-only") && Texts(w).Any(x => x.Contains("Example of “Payment”")), "examples: opens read-only in its own tab");
            Shot(w, dir, $"23-example-{theme.ToLowerInvariant()}");
            Expect(s.RenameExample(ex[0].Id, "Order created") && s.Examples(pay.Id)[0].Name == "Order created" && s.Selected?.Name == "Order created", "examples: rename");

            // Mock server on 127.0.0.1: answers with the example
            {
                // Another program may take the suggested port before this test does: then ask for a new one.
                var late = new MockSession();
                using var other = new MockServer(c);
                for (var attempt = 1; ; attempt++)
                {
                    try { other.Start(late.Port); break; }
                    catch (MockServerException) when (attempt < 10) { late = new MockSession(); }
                }
                var first = late.Port;
                late.Start(c);
                Expect(late.Running && late.Port != first, $"mock: a suggested port taken meanwhile is replaced ({first} → {late.Port}, {late.Error ?? "ok"})");
                late.Stop();
                var typed = new MockSession { Port = first };
                typed.Start(c);
                Expect(!typed.Running && typed.Port == first && typed.Error != null, "mock: a port the user typed is not swapped: " + typed.Error);
                typed.Stop();
            }
            s.StartMockServer(c.Id); Pump(4);
            var m = s.MockSession(c.Id);
            Expect(m.Running && s.Selected?.Kind == TabKind.Mock, $"mock: running on 127.0.0.1 ({m.Error ?? "ok"})");
            if (m.Running)
            {
                HttpResult? Call(string method, string path, params Header[] headers)
                {
                    var req = new ResolvedRequest { Method = method, Url = new Uri(m.Url + path), TimeoutMs = 5000 };
                    req.Headers.AddRange(headers);
                    var task2 = Http.Send(req, default);
                    while (!task2.IsCompleted) Pump(1);
                    return task2.IsFaulted ? null : task2.Result;
                }
                var hit = Call("POST", "/pay?id=9");
                Expect(hit?.Status == 201 && hit.Text == "{\"id\":42,\"status\":\"created\"}" && hit.Header("X-Mock-Test") == "yes", $"mock: answers with the saved example: {hit?.Status}");
                Expect(Call("POST", "/pay", new Header("x-mock-response-name", "Order created"))?.Status == 201, "mock: x-mock-response-name picks the example");
                var miss = Call("GET", "/nothing");
                Expect(miss?.Status == 404 && miss.Text.Contains("/pay"), "mock: no match → 404 listing the routes");
                for (int i = 0; i < 20 && m.Hits.Count < 3; i++) { Thread.Sleep(20); Pump(1); }
                Pump(3);
                Expect(m.Hits.Count >= 3 && Texts(w).Contains("no match") && Texts(w).Contains("Running"), "mock: hits logged in the tab");
                Shot(w, dir, $"24-mock-{theme.ToLowerInvariant()}");
                var toggle = w.GetVisualDescendants().OfType<Button>().FirstOrDefault(b => b.Name == "mockToggle");
                toggle?.RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); Pump(2);
                Expect(!m.Running && Texts(w).Contains("Stopped"), "mock: Stop stops it");
            }
            s.StopAllMockServers();
            s.DeleteExample(ex[0].Id); Pump(2);
            Expect(s.Examples(pay.Id).Count == 0 && !s.Tabs.Any(x => x.Kind == TabKind.Example), "examples: delete removes it and closes its tab");
            w.Close(); Pump(2);
        }
    }
}
