using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Postix.Core;

namespace Postix.UI;

/// A saved example, read-only: the request it was made with, then the response in the usual viewer.
public sealed class ExampleView : Grid
{
    public ResponseView Response { get; }

    public ExampleView(AppState s, MainWindow w, Guid exampleId)
    {
        RowDefinitions = new RowDefinitions("Auto,Auto,*");
        if (s.Workspace.Example(exampleId) is not { } x) { Children.Add(Kit.Text("This example no longer exists.", 13, cls: "secondary")); Response = null!; return; }
        var (c, r, e) = x;

        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto,Auto,Auto"), Margin = new Thickness(16, 12, 16, 8) };
        var icon = Kit.Icon(Icons.Example, 20); icon.Foreground = Kit.StatusBrush(e.Status); icon.Margin = new Thickness(0, 0, 10, 0);
        head.Children.Add(icon);
        var titles = new StackPanel { Spacing = 2 };
        titles.Children.Add(Kit.Text(e.Name, 15, FontWeight.SemiBold));
        titles.Children.Add(Kit.Text($"Example of “{r.Name}” · saved {e.Date.ToString("d MMM yyyy, HH:mm", CultureInfo.InvariantCulture)}", 12, cls: "secondary"));
        Grid.SetColumn(titles, 1); head.Children.Add(titles);
        var ro = Kit.Pill("Read-only", Kit.Brush("TextSecondary"), 11); ro.Margin = new Thickness(8, 0);
        Grid.SetColumn(ro, 2); head.Children.Add(ro);
        var open = Kit.Button("Open Request", Icons.Export, null, "Open the request this example belongs to", () => s.OpenRequest(c, r));
        Grid.SetColumn(open, 3); head.Children.Add(open);
        var more = Kit.Button(null, Icons.Dots, "ghost", "More");
        more.Margin = new Thickness(4, 0, 0, 0);
        more.Click += (_, _) =>
        {
            var m = new MenuFlyout();
            var rename = new MenuItem { Header = "Rename…" };
            rename.Click += async (_, _) => { if (await Dialogs.Ask(w, "Rename", "Example name", e.Name, "Rename") is { } n) s.RenameExample(e.Id, n); };
            var del = new MenuItem { Header = "Delete" };
            del.Click += async (_, _) => { if (await Dialogs.Confirm(w, $"Delete “{e.Name}”?", "The example is removed from its request.")) s.DeleteExample(e.Id); };
            m.Items.Add(rename); m.Items.Add(del);
            m.ShowAt(more);
        };
        Grid.SetColumn(more, 4); head.Children.Add(more);
        Children.Add(head);

        // The request it was made with ({{variables}} as written)
        var req = new StackPanel { Spacing = 4 };
        var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        line.Children.Add(new TextBlock { Text = e.Request.Method.ToUpperInvariant(), FontWeight = FontWeight.Bold, FontSize = 12.5, Foreground = Kit.MethodBrush(e.Request.Method), VerticalAlignment = VerticalAlignment.Center });
        line.Children.Add(new SelectableTextBlock { Text = e.Request.Url, FontFamily = Mono, FontSize = 12.5, VerticalAlignment = VerticalAlignment.Center });
        req.Children.Add(Kit.Card(new Border { Child = line, Padding = new Thickness(12, 8) }));
        var details = new StackPanel { Spacing = 2, Margin = new Thickness(12, 4, 12, 0) };
        foreach (var h in e.Request.Headers)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            row.Children.Add(new TextBlock { Text = h.Name + ":", FontFamily = Mono, FontSize = 12 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
            row.Children.Add(new SelectableTextBlock { Text = h.Value, FontFamily = Mono, FontSize = 12 });
            details.Children.Add(row);
        }
        if (e.Request.Body is { Length: > 0 } body)
            details.Children.Add(new SelectableTextBlock { Text = body.Length > 4000 ? body[..4000] + "…" : body, FontFamily = Mono, FontSize = 12, TextWrapping = TextWrapping.Wrap, MaxLines = 8 });
        if (details.Children.Count > 0) req.Children.Add(details);
        if (e.Truncated) req.Children.Add(new TextBlock { Text = "The response was bigger than 1 MB and was cut when saved.", FontSize = 11.5, Margin = new Thickness(12, 4, 0, 0) }.Res(TextBlock.ForegroundProperty, "Amber"));
        var reqHost = new Border { Child = req, Margin = new Thickness(16, 0, 16, 10) };
        Grid.SetRow(reqHost, 1);
        Children.Add(reqHost);

        var tab = new Tab { Kind = TabKind.Example, Name = e.Name, Execution = new Execution { Date = e.Date, Response = e.AsResult() } };
        Response = new ResponseView(s, tab);
        var respHost = new Border { Child = Response, BorderThickness = new Thickness(0, 1, 0, 0) }.Res(Border.BorderBrushProperty, "Border");
        Grid.SetRow(respHost, 2);
        Children.Add(respHost);
        Response.Render();
    }

    static FontFamily Mono => (FontFamily)Application.Current!.FindResource("Mono")!;
}

/// A collection's mock server: address, start/stop, the routes its examples make, and every request it answered.
public sealed class MockServerView : DockPanel
{
    readonly AppState s;
    readonly RequestCollection c;
    readonly MockSession m;
    readonly ContentControl head = new();
    readonly StackPanel routes = new();
    readonly StackPanel hits = new();
    public TextBlock? UrlText { get; private set; }

    public MockServerView(AppState state, RequestCollection collection)
    {
        s = state; c = collection;
        m = s.MockSession(c.Id);
        Margin = new Thickness(20, 16, 20, 16);
        DockPanel.SetDock(head, Dock.Top);
        Children.Add(head);
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("2*,16,3*") };
        var left = new DockPanel();
        var lt = Kit.Text("Routes", 13, FontWeight.SemiBold, "secondary"); lt.Margin = new Thickness(0, 0, 0, 6);
        DockPanel.SetDock(lt, Dock.Top); left.Children.Add(lt);
        left.Children.Add(new ScrollViewer { Content = routes });
        grid.Children.Add(left);
        var right = new DockPanel();
        var rt = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), Margin = new Thickness(0, 0, 0, 6) };
        rt.Children.Add(Kit.Text("Requests", 13, FontWeight.SemiBold, "secondary"));
        var clear = Kit.Button("Clear", null, "ghost", "Clear the log", () => m.ClearLog());
        Grid.SetColumn(clear, 1); rt.Children.Add(clear);
        DockPanel.SetDock(rt, Dock.Top); right.Children.Add(rt);
        right.Children.Add(Kit.Card(new ScrollViewer { Content = hits }));
        Grid.SetColumn(right, 2);
        grid.Children.Add(right);
        Children.Add(grid);
        m.Changed += Render;
        DetachedFromVisualTree += (_, _) => m.Changed -= Render;
        Render();
    }

    static FontFamily Mono => (FontFamily)Application.Current!.FindResource("Mono")!;

    void Render()
    {
        var running = m.Running;
        var top = new StackPanel { Spacing = 10, Margin = new Thickness(0, 0, 0, 14) };
        var title = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        var icon = Kit.Icon(Icons.Server, 20); icon.Res(PathIcon.ForegroundProperty, "Accent");
        title.Children.Add(icon);
        title.Children.Add(Kit.Text("Mock Server · " + c.Name, 16, FontWeight.SemiBold));
        title.Children.Add(Kit.Pill(running ? "Running" : "Stopped", Kit.Brush(running ? "Green" : "TextSecondary")));
        top.Children.Add(title);

        var bar = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto") };
        if (running)
        {
            var url = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            UrlText = new TextBlock { Text = m.Url, FontFamily = Mono, FontSize = 13, VerticalAlignment = VerticalAlignment.Center };
            url.Children.Add(UrlText);
            url.Children.Add(Kit.CopyButton("Copy the address", () => m.Url));
            bar.Children.Add(Kit.Card(new Border { Child = url, Padding = new Thickness(12, 4) }));
        }
        else
        {
            var port = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            port.Children.Add(Kit.Text("Port", 13));
            var box = new TextBox { Text = m.Port.ToString(), Width = 90 };
            box.TextChanged += (_, _) => { if (int.TryParse(box.Text, out var p)) m.Port = p; };
            port.Children.Add(box);
            bar.Children.Add(port);
        }
        var note = new TextBlock { Text = running ? "Only this computer can reach it. Point {{baseUrl}} here." : "Answers with this collection's saved examples, on 127.0.0.1 only.", FontSize = 12, Margin = new Thickness(12, 0), VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap }
            .Res(TextBlock.ForegroundProperty, "TextSecondary");
        Grid.SetColumn(note, 1); bar.Children.Add(note);
        var go = Kit.Button(running ? "Stop" : "Start", running ? Icons.Stop : Icons.Play, running ? "danger" : "primary", running ? "Stop the mock server" : "Start the mock server",
            () => { if (m.Running) m.Stop(); else m.Start(c); });
        go.Name = "mockToggle";
        Grid.SetColumn(go, 2); bar.Children.Add(go);
        top.Children.Add(bar);
        if (m.Error != null) top.Children.Add(new TextBlock { Text = m.Error, FontSize = 12, TextWrapping = TextWrapping.Wrap, Foreground = Kit.Brush("Red") });
        top.Children.Add(Kit.HLine());
        head.Content = top;

        routes.Children.Clear();
        var matcher = new MockMatcher(c);
        if (matcher.Routes.Count == 0)
            routes.Children.Add(new TextBlock { Text = "No examples yet. Send a request, then use “Save as Example” on its response.", FontSize = 12, TextWrapping = TextWrapping.Wrap }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        foreach (var r in matcher.Routes)
        {
            var g = new Grid { ColumnDefinitions = new ColumnDefinitions("58,*,Auto"), Margin = new Thickness(0, 3) };
            g.Children.Add(new TextBlock { Text = r.Method, FontSize = 10.5, FontWeight = FontWeight.Bold, Foreground = Kit.MethodBrush(r.Method), VerticalAlignment = VerticalAlignment.Center });
            var p = new TextBlock { Text = r.PathText, FontFamily = Mono, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
            ToolTip.SetTip(p, $"{r.RequestName} · {r.Example.Name}");
            Grid.SetColumn(p, 1); g.Children.Add(p);
            var st = new TextBlock { Text = r.Example.Status.ToString(), FontSize = 11.5, FontWeight = FontWeight.SemiBold, Foreground = Kit.StatusBrush(r.Example.Status), VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(st, 2); g.Children.Add(st);
            routes.Children.Add(g);
        }

        hits.Children.Clear();
        var header = HitRow("Time", "Method", "Path", "Example", "Status", "Time, ms", null, true);
        header.Res(Border.BackgroundProperty, "SurfaceAlt");
        hits.Children.Add(header);
        if (m.Hits.Count == 0)
            hits.Children.Add(new TextBlock { Text = running ? "Waiting for requests…" : "Start the server, then send requests to its address.", FontSize = 12, Margin = new Thickness(12, 10) }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
        foreach (var h in m.Hits.Take(200))
            hits.Children.Add(HitRow(h.Date.ToString("HH:mm:ss"), h.Method, h.Path, h.Example ?? "no match", h.Status.ToString(), h.DurationMs.ToString("0.0", CultureInfo.InvariantCulture), h, false));
    }

    static Border HitRow(string time, string method, string path, string example, string status, string ms, MockHit? h, bool header)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("70,60,*,140,52,64"), Margin = new Thickness(12, 5) };
        TextBlock T(string text, int col, IBrush? color = null, bool mono = false, bool bold = false)
        {
            var tb = new TextBlock { Text = text, FontSize = header ? 11 : 12, FontWeight = header || bold ? FontWeight.SemiBold : FontWeight.Normal, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
            if (mono) tb.FontFamily = Mono;
            if (color != null) tb.Foreground = color; else if (header) tb.Res(TextBlock.ForegroundProperty, "TextSecondary");
            Grid.SetColumn(tb, col); g.Children.Add(tb);
            return tb;
        }
        T(time, 0, header ? null : Kit.Brush("TextSecondary"));
        T(method, 1, header ? null : Kit.MethodBrush(method), bold: !header);
        T(path, 2, null, mono: !header);
        T(example, 3, h != null && h.Example == null ? Kit.Brush("Red") : null);
        T(status, 4, h != null ? Kit.StatusBrush(h.Status) : null, bold: !header);
        T(ms, 5, header ? null : Kit.Brush("TextSecondary"));
        return new Border { Child = g, BorderThickness = new Thickness(0, 0, 0, 1) }.Res(Border.BorderBrushProperty, "Border");
    }
}
