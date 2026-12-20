using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using Postix.Core;

namespace Postix.UI;

public static partial class UiCheck
{
    /// pm.visualizer: the Visualize tab appears only when a script set a page; without WebView2 (this Mac build)
    /// the page opens in the browser (the opener is replaced here: nothing opens for real).
    static void VisualizerChecks(string dir)
    {
        foreach (var theme in new[] { "Light", "Dark" })
        {
            var (s, w, c, pay) = FeatureWindow(theme);
            s.OpenRequest(c, pay);
            var t = s.Selected!;
            var page = Visualizer.Render("<h3>Users ({{users.length}})</h3><table id=\"users\">{{#each users}}<tr><td>{{id}}</td><td>{{name}}</td></tr>{{/each}}</table>",
                "{\"users\":[{\"id\":1,\"name\":\"Ann\"},{\"id\":2,\"name\":\"<Eve>\"}]}");
            t.Execution = new Execution { Response = new HttpResult { Status = 200, Reason = "OK", Body = "{}"u8.ToArray(), DurationMs = 5 } };
            s.Changed(t); Pump(3);
            Expect(!Texts(w).Contains("Visualize"), "visualizer: no Visualize tab when no script set one");
            t.Execution.Visualization = page;
            t.ResponseSection = "Visualize";
            s.Changed(t); Pump(4);
            var pane = w.CurrentRequestView!.Response.Visualize;
            Expect(Texts(w).Contains("Visualize") && pane != null, $"visualizer: the Visualize tab shows the page ({theme})");
            Expect(pane?.Fallback == !OperatingSystem.IsWindows() || VisualizerPane.WebViewAvailable, "visualizer: WebView2 on Windows, the browser fallback elsewhere");
            if (pane is { Fallback: true })
            {
                string? opened = null;
                var keep = VisualizerPane.Open;
                VisualizerPane.Open = u => opened = u;
                pane.GetVisualDescendants().OfType<Button>().First(b => b.Name == "visualizeOpen").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                VisualizerPane.Open = keep;
                var html = pane.WrittenFile != null ? File.ReadAllText(pane.WrittenFile) : "";
                Expect(opened?.StartsWith("file:") == true && html.Contains("<td>&lt;Eve&gt;</td>") && html.Contains("<meta charset=\"utf-8\">"), "visualizer: Open in Browser writes the page and opens it");
                if (pane.WrittenFile != null) File.Delete(pane.WrittenFile);
                Expect(pane.GetVisualDescendants().OfType<SelectableTextBlock>().Any(x => x.Text?.Contains("<table id=\"users\">") == true), "visualizer: the page source is shown");
            }
            Shot(w, dir, $"25-visualize-{theme.ToLowerInvariant()}");
            t.Execution.Visualization = Visualizer.Render("{{#each x}}open", "{}");
            s.Changed(t); Pump(3);
            Expect(Texts(w).Contains("The visualizer template has an error"), "visualizer: a bad template explains itself");
            t.Execution.Visualization = null;
            s.Changed(t); Pump(3);
            Expect(t.ResponseSection == "Body", "visualizer: back to Body when the page is gone");
            w.Close(); Pump(2);
        }
    }
}
