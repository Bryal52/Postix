using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Input;
using Avalonia.VisualTree;
using Postix.Core;

namespace Postix.UI;

public static partial class UiCheck
{
    static (AppState s, MainWindow w, RequestCollection c, Node pay) FeatureWindow(string theme)
    {
        App.ApplyTheme(theme);
        var (ws, c, pay) = Sample();
        var s = new AppState(Path.Combine(Path.GetTempPath(), "postix-ui-check-" + Guid.NewGuid().ToString("N")), persist: false);
        s.LoadPreview(ws, Array.Empty<Tab>());
        var w = new MainWindow(s) { Width = 1280, Height = 820 };
        w.Show();
        Pump(6);
        return (s, w, c, pay);
    }

    static IEnumerable<string> Texts(Visual v) => v.GetVisualDescendants().OfType<TextBlock>().Where(t => t.IsEffectivelyVisible).Select(t => t.Text ?? string.Concat(t.Inlines?.OfType<Avalonia.Controls.Documents.Run>().Select(r => r.Text) ?? []));

    /// Ctrl+K: the panel opens, finds a request, a variable name (never a value), history and a response body; Enter opens.
    static void SearchChecks(string dir)
    {
        foreach (var theme in new[] { "Light", "Dark" })
        {
            var (s, w, c, pay) = FeatureWindow(theme);
            s.History.Add(new HistoryItem
            {
                Name = "Payment", Spec = pay.Spec!.Copy(),
                Execution = new Execution { Sent = new() { Method = "POST", Url = "https://api.test/pay?id=7" }, Response = new HttpResult { Status = 200, Body = System.Text.Encoding.UTF8.GetBytes("{\"status\":\"paid\",\"rrn\":\"RRN-7731\"}") } },
            });
            w.KeyPress(Key.K, RawInputModifiers.Control, PhysicalKey.K, "k");
            Pump(3);
            var panel = w.SearchView;
            Expect(panel != null, $"search: Ctrl+K opens the panel ({theme})");
            if (panel == null) { w.Close(); continue; }
            panel.SearchNow("pay");
            Pump(4);
            Shot(w, dir, $"20-search-{theme.ToLowerInvariant()}");
            Expect(panel.Result.Hits.FirstOrDefault() is { Title: "Payment", Section: Search.Section.Requests, Subtitle: "Bank / Payments" }, $"search: the request first, with its folder ({theme})");
            Expect(Texts(panel).Contains("REQUESTS") && Texts(panel).Contains("HISTORY"), "search: grouped under section titles");
            panel.SearchNow("token");
            Pump(2);
            Expect(panel.Result.Hits.Any(h => h.Section == Search.Section.Environments && h.Field == "Variable") && panel.Result.Hits.All(h => !(h.Snippet ?? "").Contains("old")), "search: variable names, never their values");
            panel.SearchNow("RRN-7731");
            Pump(2);
            Expect(panel.Result.Hits.Count == 1 && panel.Result.Hits[0].Section == Search.Section.Responses, "search: response bodies from history");
            panel.SearchNow("status");
            Pump(2);
            var before = panel.Selection;
            panel.Field.RaiseEvent(new KeyEventArgs { RoutedEvent = InputElement.KeyDownEvent, Key = Key.Down, Source = panel.Field });
            Pump(1);
            Expect(panel.Selection == before + 1, "search: Down moves the selection");
            panel.SearchNow("Payment");
            Pump(1);
            panel.Field.RaiseEvent(new KeyEventArgs { RoutedEvent = InputElement.KeyDownEvent, Key = Key.Enter, Source = panel.Field });
            Pump(3);
            Expect(w.SearchView == null && s.Selected?.NodeId == pay.Id, "search: Enter opens the request and closes the panel");
            w.ShowSearch(); Pump(1);
            w.SearchView!.Field.RaiseEvent(new KeyEventArgs { RoutedEvent = InputElement.KeyDownEvent, Key = Key.Escape, Source = w.SearchView.Field });
            Pump(1);
            Expect(w.SearchView == null, "search: Esc closes the panel");
            w.Close(); Pump(2);
        }
    }

    /// Compare with…: the previous response of the tab against the new one, by fields, lines and headers.
    static void CompareChecks(string dir)
    {
        foreach (var theme in new[] { "Light", "Dark" })
        {
            var (s, w, c, pay) = FeatureWindow(theme);
            s.OpenRequest(c, pay);
            var t = s.Selected!;
            HttpResult R(int status, string body, string ver) => new()
            {
                Status = status, Reason = Http.Reason(status), DurationMs = 10,
                Headers = { new("Content-Type", "application/json"), new("Date", "d" + ver), new("X-Ver", ver) }, Body = System.Text.Encoding.UTF8.GetBytes(body),
            };
            s.PreviousExecutions[t.Id] = new Execution { Response = R(202, "{\"id\":7,\"status\":\"pending\",\"amount\":100,\"items\":[1,2]}", "1") };
            t.Execution = new Execution { Response = R(200, "{\"id\":7,\"status\":\"approved\",\"amount\":100,\"items\":[1,2,3],\"rrn\":\"R1\"}", "2") };
            s.Changed(t); Pump(3);
            var rv = w.CurrentRequestView!.Response;
            var items = rv.Menu().Items.OfType<MenuItem>().Select(m => m.Header as string).ToList();
            Expect(rv.MenuButton != null && items.Contains("Save as Example…") && items.Contains("Compare with…"), $"compare: the response menu offers Save as Example and Compare ({theme}): {string.Join(", ", items)}");
            var cw = new CompareWindow(s, t);
            cw.Show(); Pump(4);
            Expect(cw.Sources.FirstOrDefault()?.Id == "prev", "compare: the previous response is offered first");
            var d = cw.Diff;
            Expect(d?.Status is { Old: 202, New: 200 } && (d.Fields ?? new()).Select(f => f.Path).OrderBy(p => p).SequenceEqual(new[] { "$.items[2]", "$.rrn", "$.status" })
                   && d.Headers.Select(h => h.Path).SequenceEqual(new[] { "X-Ver" }), "compare: status, fields and headers (Date left out)");
            Shot(cw, dir, $"21-compare-{theme.ToLowerInvariant()}");
            Expect(Texts(cw).Contains("Status 202 → 200") && Texts(cw).Contains("3 fields changed"), "compare: summary pills");
            cw.ShowMode("Lines"); Pump(3);
            Shot(cw, dir, $"22-compare-lines-{theme.ToLowerInvariant()}");
            Expect(cw.GetVisualDescendants().OfType<SelectableTextBlock>().Any(x => x.Text?.Contains("\"approved\"") == true), "compare: lines view shows the changed line");
            cw.Close();
            var empty = new CompareWindow(s, new Tab { Execution = t.Execution });
            empty.Show(); Pump(2);
            Expect(Texts(empty).Contains("Nothing to compare with yet"), "compare: nothing to compare explains itself");
            empty.Close();
            w.Close(); Pump(2);
        }
    }
}
