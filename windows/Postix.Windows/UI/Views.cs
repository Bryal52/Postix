using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Postix.Core;

namespace Postix.UI;

/// The response: sections on the left; status · arrival time · coloured duration · size on the right.
public sealed class ResponseView : Grid
{
    readonly AppState s;
    readonly Tab t;
    public TextBlock? Arrival { get; private set; }
    public TextBlock? Duration { get; private set; }
    /// Request tabs: the "…" menu offers these (set by the request view).
    public Action? SaveExample { get; set; }
    public Action? Compare { get; set; }
    public Button? MenuButton { get; private set; }
    public VisualizerPane? Visualize { get; private set; }

    public ResponseView(AppState state, Tab tab) { s = state; t = tab; }

    public void Render()
    {
        Children.Clear();
        RowDefinitions.Clear();
        Arrival = Duration = null;
        if (t.Execution is not { } ex)
        {
            Children.Add(Placeholder(t.Running != null ? "Sending request…" : "Press Send to get a response"));
            return;
        }
        RowDefinitions = new RowDefinitions("Auto,*");
        var header = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto,Auto"), Margin = new Thickness(10, 4, 10, 0) };
        // Visualize only when the last run set a visualizer (pm.visualizer.set), as in Postman
        var showVis = ex.Visualization != null && Feature.IsOn(Feature.Visualizer);
        var names = showVis ? new[] { "Body", "Headers", "Cookies", "Tests", "Console", "Visualize" } : new[] { "Body", "Headers", "Cookies", "Tests", "Console" };
        if (t.ResponseSection == "Visualize" && !showVis) t.ResponseSection = "Body";
        string? Badge(string n) => n switch
        {
            "Headers" => ex.Response?.Headers.Count is int c and > 0 ? c.ToString() : null,
            "Cookies" => Cookies(ex).Count is var c && c > 0 ? c.ToString() : null,
            "Tests" => ex.Tests.Count > 0 || ex.ScriptError != null ? $"{ex.Passed}/{ex.Tests.Count}" : null,
            "Console" => ex.Logs.Count > 0 ? ex.Logs.Count.ToString() : null,
            _ => null,
        };
        header.Children.Add(Kit.Sections(names.Select(n => (n, Badge(n))), t.ResponseSection, n => { t.ResponseSection = n; Render(); }));
        var status = Status(ex);
        Grid.SetColumn(status, 1);
        header.Children.Add(status);
        var copy = Kit.CopyButton("Copy", () => CopyText(ex));
        Grid.SetColumn(copy, 2);
        header.Children.Add(copy);
        MenuButton = null;
        if (ex.Response != null && ((SaveExample != null && Feature.IsOn(Feature.Examples)) || (Compare != null && Feature.IsOn(Feature.Compare))))
        {
            var more = Kit.Button(null, Icons.Dots, "ghost", "More: save as example, compare");
            more.Name = "responseMenu";
            more.Click += (_, _) => Menu().ShowAt(more);
            MenuButton = more;
            Grid.SetColumn(more, 3);
            header.Children.Add(more);
        }
        var headerHost = new Border { Child = header, BorderThickness = new Thickness(0, 0, 0, 1) }.Res(Border.BorderBrushProperty, "Border");
        Children.Add(headerHost);
        var content = Content(ex);
        Grid.SetRow(content, 1);
        Children.Add(content);
    }

    /// "Save as Example…" (with the reason when it can't) and "Compare with…".
    public MenuFlyout Menu()
    {
        var m = new MenuFlyout();
        if (SaveExample != null && Feature.IsOn(Feature.Examples))
        {
            var blocker = s.ExampleBlocker(t);
            var save = new MenuItem { Header = blocker == null ? "Save as Example…" : $"Save as Example… ({blocker.ToLowerInvariant()})", IsEnabled = blocker == null };
            save.Click += (_, _) => SaveExample();
            m.Items.Add(save);
        }
        if (Compare != null && Feature.IsOn(Feature.Compare))
        {
            var cmp = new MenuItem { Header = "Compare with…" };
            cmp.Click += (_, _) => Compare();
            m.Items.Add(cmp);
        }
        return m;
    }

    static Control Placeholder(string text)
    {
        var p = new StackPanel { Spacing = 10, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        var icon = Kit.Icon(Icons.Send, 28); icon.HorizontalAlignment = HorizontalAlignment.Center;
        icon.Res(PathIcon.ForegroundProperty, "Accent"); icon.Opacity = 0.6;
        p.Children.Add(icon);
        p.Children.Add(Kit.Text(text, 13, cls: "secondary"));
        return p;
    }

    Control Status(Execution ex)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0) };
        if (ex.Response is { } r)
        {
            row.Children.Add(Kit.Pill($"{r.Status} {r.Reason}".Trim(), Kit.StatusBrush(r.Status)));
            Arrival = new TextBlock { Text = r.ReceivedAt.ToString("HH:mm:ss"), FontSize = 11.5, VerticalAlignment = VerticalAlignment.Center }.Res(TextBlock.ForegroundProperty, "TextSecondary");
            ToolTip.SetTip(Arrival, "Received " + r.ReceivedAt.ToString("d MMMM yyyy, HH:mm:ss", System.Globalization.CultureInfo.InvariantCulture));
            row.Children.Add(Arrival);
            Duration = new TextBlock { Text = Kit.DurationText(r.DurationMs), FontSize = 12, FontWeight = FontWeight.SemiBold, Foreground = Kit.DurationBrush(r.DurationMs), VerticalAlignment = VerticalAlignment.Center };
            ToolTip.SetTip(Duration, "Time from sending the request to the last byte of the response");
            row.Children.Add(Duration);
            row.Children.Add(new TextBlock { Text = Size(r.Body.Length), FontSize = 12, VerticalAlignment = VerticalAlignment.Center }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        }
        else if (ex.Skipped) row.Children.Add(Kit.Pill("Skipped", Kit.Brush("TextSecondary")));
        else if (NetworkMode.IsOfflineBlock(ex.Error)) row.Children.Add(Kit.Pill("Offline", Kit.Brush("Amber")));
        else row.Children.Add(Kit.Pill("Error", Kit.Brush("Red")));
        return row;
    }

    public static string Size(long n) => n < 1024 ? FormattableString.Invariant($"{n} B") : n < 1 << 20 ? FormattableString.Invariant($"{n / 1024.0:0.#} KB") : FormattableString.Invariant($"{n / 1048576.0:0.##} MB");

    static List<(string name, string value)> Cookies(Execution ex) =>
        ex.Response?.Headers.Where(h => h.Name.Equals("Set-Cookie", StringComparison.OrdinalIgnoreCase))
            .Select(h => { var first = h.Value.Split(';')[0]; var eq = first.IndexOf('='); return eq < 0 ? (first, "") : (first[..eq].Trim(), first[(eq + 1)..].Trim()); }).ToList() ?? new();

    string BodyText(HttpResult r, bool pretty)
    {
        var text = r.Text;
        if (!pretty) return text;
        var type = r.Header("Content-Type") ?? "";
        var trimmed = text.TrimStart();
        if (type.Contains("json") || trimmed.StartsWith('{') || trimmed.StartsWith('[')) return JsonFormat.Pretty(text);
        if ((type.Contains("xml") || (type.Length == 0 || type.Contains("text/plain")) && trimmed.StartsWith('<')) && text.Length < 8_000_000) return XmlFormat.Pretty(text) ?? text;
        return text;
    }

    string CopyText(Execution ex) => t.ResponseSection switch
    {
        "Headers" => string.Join("\n", ex.Response?.Headers.Select(h => $"{h.Name}: {h.Value}") ?? []),
        "Cookies" => string.Join("\n", Cookies(ex).Select(c => $"{c.name}={c.value}")),
        "Tests" => string.Join("\n", ex.Tests.Select(x => $"{(x.Passed ? "PASS" : "FAIL")} {x.Name}{(x.Error != null ? " — " + x.Error : "")}")),
        "Console" => string.Join("\n", ex.Logs),
        _ => ex.Response is { } r ? BodyText(r, t.Pretty) : ex.Error ?? "",
    };

    Control Content(Execution ex)
    {
        var pad = new Thickness(16, 10, 16, 12);
        if (ex.Response == null && NetworkMode.IsOfflineBlock(ex.Error))
            return OfflinePanel.Build(ex.Error!, () => { NetworkModeController.Shared.SetOnline(true); _ = s.Send(t); });
        if (ex.Response == null && t.ResponseSection is "Body" or "Headers" or "Cookies")
        {
            var p = new StackPanel { Spacing = 6, Margin = pad };
            p.Children.Add(Kit.Text(ex.Skipped ? "The request was skipped by pm.execution.skipRequest()" : "Could not send the request", 13.5, FontWeight.SemiBold));
            if (ex.Error != null) p.Children.Add(new SelectableTextBlock { Text = ex.Error, TextWrapping = TextWrapping.Wrap, Foreground = Kit.Brush("Red") });
            return p;
        }
        switch (t.ResponseSection)
        {
            case "Headers":
            {
                var list = new StackPanel { Margin = pad, Spacing = 4 };
                foreach (var h in ex.Response!.Headers) list.Children.Add(KeyValue(h.Name, h.Value));
                return new ScrollViewer { Content = list };
            }
            case "Cookies":
            {
                var list = new StackPanel { Margin = pad, Spacing = 4 };
                var cookies = Cookies(ex);
                if (cookies.Count == 0) list.Children.Add(Kit.Text("No cookies", 13, cls: "secondary"));
                foreach (var (n, v) in cookies) list.Children.Add(KeyValue(n, v));
                return new ScrollViewer { Content = list };
            }
            case "Tests":
            {
                var list = new StackPanel { Margin = pad, Spacing = 6 };
                if (ex.ScriptError != null) list.Children.Add(new SelectableTextBlock { Text = ex.ScriptError, Foreground = Kit.Brush("Red"), TextWrapping = TextWrapping.Wrap });
                if (ex.Tests.Count == 0 && ex.ScriptError == null) list.Children.Add(Kit.Text("No tests. Write them in Scripts → Post-response with pm.test(…).", 13, cls: "secondary"));
                foreach (var x in ex.Tests)
                {
                    var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
                    row.Children.Add(Kit.Pill(x.Skipped ? "SKIP" : x.Passed ? "PASS" : "FAIL", Kit.Brush(x.Skipped ? "TextSecondary" : x.Passed ? "Green" : "Red"), 10.5));
                    row.Children.Add(Kit.Text(x.Name, 13));
                    if (x.Error != null) row.Children.Add(new TextBlock { Text = x.Error, FontSize = 12.5, VerticalAlignment = VerticalAlignment.Center }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
                    list.Children.Add(row);
                }
                return new ScrollViewer { Content = list };
            }
            case "Visualize" when ex.Visualization is { } v:
                Visualize = new VisualizerPane(v);
                return Visualize;
            case "Console":
            {
                var text = ex.Logs.Count == 0 ? "Nothing logged. console.log(…) in scripts writes here." : string.Join("\n", ex.Logs);
                return new ScrollViewer { Content = new SelectableTextBlock { Text = text, Margin = pad, FontFamily = (FontFamily)Application.Current!.FindResource("Mono")!, FontSize = 12.5, TextWrapping = TextWrapping.Wrap } };
            }
            default:
            {
                var r = ex.Response!;
                var g = new Grid { RowDefinitions = new RowDefinitions("Auto,*") };
                var bar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, Margin = new Thickness(12, 6, 12, 0) };
                foreach (var (label, pretty) in new[] { ("Pretty", true), ("Raw", false) })
                {
                    var b = Kit.Button(label, null, "section", null, () => { t.Pretty = pretty; Render(); });
                    if (t.Pretty == pretty) b.Classes.Add("selected");
                    bar.Children.Add(b);
                }
                g.Children.Add(bar);
                var text = BodyText(r, t.Pretty);
                var isJson = t.Pretty && text.TrimStart() is var tr && (tr.StartsWith('{') || tr.StartsWith('['));
                // Big bodies: only the lines on screen are laid out (CodeView); small ones stay one selectable block
                var scroll = CodeView.For(text.Length > 20_000_000 ? text[..20_000_000] + "\n… (cut: the response is too big to show whole; Copy takes all of it)" : text, isJson, pad);
                Grid.SetRow(scroll, 1);
                g.Children.Add(scroll);
                return g;
            }
        }
    }

    static Control KeyValue(string k, string v)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("240,*") };
        g.Children.Add(new SelectableTextBlock { Text = k, FontWeight = FontWeight.SemiBold, FontSize = 12.5 });
        var val = new SelectableTextBlock { Text = v, FontSize = 12.5, TextWrapping = TextWrapping.Wrap };
        Grid.SetColumn(val, 1); g.Children.Add(val);
        return g;
    }
}

/// An environment or Globals: Variable | Value | Type rows. Secret values are hidden until the eye is pressed.
public sealed class EnvironmentView : DockPanel
{
    readonly AppState s;
    readonly List<EnvVariable> rows;
    readonly StackPanel list = new();
    bool reveal;
    static readonly string[] Types = { "Default", "Secret", "Pre-script", "Post-script" };

    public EnvironmentView(AppState state, string title, List<EnvVariable> values, Action<string>? rename)
    {
        s = state; rows = values;
        Margin = new Thickness(20, 16, 20, 16);
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), Margin = new Thickness(0, 0, 0, 12) };
        if (rename != null)
        {
            var name = new TextBox { Text = title, FontSize = 16, FontWeight = FontWeight.SemiBold, MaxWidth = 420, HorizontalAlignment = HorizontalAlignment.Left };
            name.Classes.Add("url");
            name.LostFocus += (_, _) => { if ((name.Text ?? "").Trim() is { Length: > 0 } n && n != title) rename(n); };
            head.Children.Add(name);
        }
        else head.Children.Add(Kit.Text(title, 16, FontWeight.SemiBold));
        var eye = Kit.Button("Show secrets", Icons.Eye, "ghost", "Show or hide the values of Secret rows");
        eye.Click += (_, _) => { reveal = !reveal; Render(); };
        Grid.SetColumn(eye, 1);
        head.Children.Add(eye);
        DockPanel.SetDock(head, Dock.Top);
        Children.Add(head);
        var note = new TextBlock
        {
            Text = rename == null ? "Globals are available in every request and environment." : "Use a variable as {{name}} in URLs, headers, bodies and scripts. Secret values are stored encrypted for your Windows user.",
            TextWrapping = TextWrapping.Wrap, FontSize = 12.5, Margin = new Thickness(0, 0, 0, 10),
        }.Res(TextBlock.ForegroundProperty, "TextSecondary");
        DockPanel.SetDock(note, Dock.Top);
        Children.Add(note);
        var card = Kit.Card(list);
        card.ClipToBounds = true;
        Children.Add(new ScrollViewer { Content = card, VerticalAlignment = VerticalAlignment.Top });
        Render();
    }

    void Changed() => s.WorkspaceEdited(redraw: false);

    Grid RowGrid() => new() { ColumnDefinitions = new ColumnDefinitions("34,220,*,130,30"), MinHeight = 30 };

    void Render()
    {
        list.Children.Clear();
        var header = RowGrid();
        header.Res(Panel.BackgroundProperty, "SurfaceAlt");
        foreach (var (text, col) in new[] { ("Variable", 1), ("Value", 2), ("Type", 3) })
        {
            var tb = Kit.Text(text, 11.5, FontWeight.SemiBold, "secondary"); tb.Margin = new Thickness(8, 0);
            Grid.SetColumn(tb, col); header.Children.Add(tb);
        }
        list.Children.Add(header);
        // Big environments create only the rows on screen
        if (rows.Count > KvTable.VirtualizeAbove)
        {
            items = new Avalonia.Collections.AvaloniaList<EnvSlot>(rows.Select(r => new EnvSlot { V = r })) { new EnvSlot() };
            list.Children.Add(new ItemsControl
            {
                ItemsSource = items,
                ItemsPanel = new Avalonia.Controls.Templates.FuncTemplate<Panel?>(() => new VirtualizingStackPanel()),
                ItemTemplate = new Avalonia.Controls.Templates.FuncDataTemplate<EnvSlot>((slot, _) => Row(slot), supportsRecycling: false),
            });
        }
        else
        {
            items = null;
            foreach (var v in rows) list.Children.Add(Row(new EnvSlot { V = v }));
            list.Children.Add(Row(new EnvSlot()));
        }
    }

    /// One row: null until the "Add new variable" row gets typed into.
    sealed class EnvSlot { public EnvVariable? V; }
    Avalonia.Collections.AvaloniaList<EnvSlot>? items;

    Control Row(EnvSlot slot)
    {
        var v = slot.V;
        var border = new Border { BorderThickness = new Thickness(0, 1, 0, 0) }.Res(Border.BorderBrushProperty, "Border");
        var g = RowGrid();
        var on = new CheckBox { IsChecked = v?.Enabled ?? true, IsVisible = v != null, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(6, 0, 0, 0) };
        var key = new TextBox { Text = v?.Key ?? "", Watermark = v == null ? "Add new variable" : "" };
        var secret = v?.Type == EnvValueType.secret && !reveal;
        var value = new TextBox { Text = v?.Value ?? "", PasswordChar = secret ? '•' : '\0', AcceptsReturn = v?.IsScript == true, TextWrapping = v?.IsScript == true ? TextWrapping.Wrap : TextWrapping.NoWrap };
        if (v?.IsScript == true) { value.Classes.Add("code"); value.MinHeight = 60; }
        key.Classes.Add("cell"); value.Classes.Add("cell");
        var type = new ComboBox { ItemsSource = Types, SelectedIndex = (int)(v?.Type ?? EnvValueType.@default), IsVisible = v != null, FontSize = 12, MinHeight = 26, Margin = new Thickness(2), HorizontalAlignment = HorizontalAlignment.Stretch };
        var del = new Button { Content = Kit.Icon(Icons.Close, 10), IsVisible = v != null, VerticalAlignment = VerticalAlignment.Center };
        del.Classes.Add("ghost");
        Grid.SetColumn(on, 0); Grid.SetColumn(key, 1); Grid.SetColumn(value, 2); Grid.SetColumn(type, 3); Grid.SetColumn(del, 4);
        g.Children.Add(on); g.Children.Add(key); g.Children.Add(value); g.Children.Add(type); g.Children.Add(del);
        border.Child = g;
        var row = v;
        void Ensure()
        {
            if (row != null) return;
            row = new EnvVariable();
            rows.Add(row);
            slot.V = row;
            on.IsVisible = type.IsVisible = del.IsVisible = true; key.Watermark = "";
            if (items != null) items.Add(new EnvSlot()); else list.Children.Add(Row(new EnvSlot()));
        }
        key.TextChanged += (_, _) => { if (row == null ? string.IsNullOrEmpty(key.Text) : row.Key == (key.Text ?? "")) return; Ensure(); row!.Key = key.Text ?? ""; Changed(); };
        value.TextChanged += (_, _) => { if (row == null ? string.IsNullOrEmpty(value.Text) : row.Value == (value.Text ?? "")) return; Ensure(); row!.Value = value.Text ?? ""; Changed(); };
        on.IsCheckedChanged += (_, _) => { if (row == null || row.Enabled == (on.IsChecked == true)) return; row.Enabled = on.IsChecked == true; Changed(); };
        type.SelectionChanged += (_, _) =>
        {
            if (row == null || type.SelectedIndex < 0 || (int)row.Type == type.SelectedIndex) return;
            row.Type = (EnvValueType)type.SelectedIndex;
            Changed();
            Render();
        };
        del.Click += (_, _) => { if (row == null) return; rows.Remove(row); Changed(); Render(); };
        return border;
    }
}

/// A collection: its variables and the scripts that run around every request in it.
public sealed class CollectionView : DockPanel
{
    public CollectionView(AppState s, RequestCollection c)
    {
        Margin = new Thickness(20, 16, 20, 16);
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), Margin = new Thickness(0, 0, 0, 12) };
        var name = new TextBox { Text = c.Name, FontSize = 16, FontWeight = FontWeight.SemiBold, MaxWidth = 420, HorizontalAlignment = HorizontalAlignment.Left };
        name.Classes.Add("url");
        name.LostFocus += (_, _) => { if ((name.Text ?? "").Trim() is { Length: > 0 } n && n != c.Name) s.Rename(c.Id, n); };
        head.Children.Add(name);
        var run = Kit.Button("Run", Icons.Play, "primary", "Run every request of the collection", () => s.OpenSpecial(TabKind.Runner, c.Id, "Run · " + c.Name));
        Grid.SetColumn(run, 1);
        head.Children.Add(run);
        DockPanel.SetDock(head, Dock.Top);
        Children.Add(head);

        var content = new StackPanel { Spacing = 10 };
        content.Children.Add(Kit.Text("Variables", 13, FontWeight.SemiBold));
        content.Children.Add(new TextBlock { Text = "Collection variables are used when the active environment doesn't have the name.", FontSize = 12.5 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        content.Children.Add(new KvTable(c.Variables, () => s.WorkspaceEdited(redraw: false), keyHint: "Variable"));
        content.Children.Add(DocsUi.CollectionSection(() => TopLevel.GetTopLevel(this) as Window, s, c));
        foreach (var (label, pre) in new[] { ("Pre-request script (runs before every request in the collection)", true), ("Post-response script (runs after every request)", false) })
        {
            content.Children.Add(Kit.Text(label, 13, FontWeight.SemiBold));
            var tb = new TextBox { Text = pre ? c.Scripts.Pre : c.Scripts.Post, MinHeight = 120, Watermark = pre ? "Your script goes here. We're ready! 🚀" : "Your tests go here. Bring it on! 🎯" };
            tb.Classes.Add("code");
            tb.TextChanged += (_, _) => { if (pre) c.Scripts.Pre = tb.Text ?? ""; else c.Scripts.Post = tb.Text ?? ""; s.WorkspaceEdited(redraw: false); };
            content.Children.Add(tb);
        }
        Children.Add(new ScrollViewer { Content = content });
    }
}

/// Runs every request of a collection in order, a number of times, and lists the results.
public sealed class RunnerView : DockPanel
{
    readonly AppState s;
    readonly RequestCollection c;
    readonly StackPanel results = new() { Spacing = 1 };
    readonly TextBlock summary = new() { FontSize = 13, VerticalAlignment = VerticalAlignment.Center };
    CancellationTokenSource? running;
    /// The data file (CSV / JSON): one row per iteration.
    public RunData? Data { get; private set; }
    readonly TextBlock dataName = new() { FontSize = 12.5, VerticalAlignment = VerticalAlignment.Center, MaxWidth = 260, TextTrimming = TextTrimming.CharacterEllipsis };
    readonly StackPanel dataPreview = new() { Spacing = 0 };
    NumericUpDown? iterationsBox;
    Button? clearData;

    public RunnerView(AppState state, RequestCollection collection)
    {
        s = state; c = collection;
        Margin = new Thickness(20, 16, 20, 16);
        var requests = c.AllNodes().Where(n => !n.IsFolder).ToList();
        var head = new StackPanel { Spacing = 10, Margin = new Thickness(0, 0, 0, 12) };
        head.Children.Add(Kit.Text("Run · " + c.Name, 16, FontWeight.SemiBold));
        head.Children.Add(new TextBlock { Text = $"{requests.Count} request(s), in order, with environment: {s.Workspace.ActiveEnvironment?.Name ?? "none"}", FontSize = 12.5 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        var controls = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        var iterations = new NumericUpDown { Value = 1, Minimum = 1, Maximum = 1000, Increment = 1, FormatString = "0", Width = 120 };
        var delay = new NumericUpDown { Value = 0, Minimum = 0, Maximum = 60000, Increment = 100, FormatString = "0", Width = 130 };
        var go = new Button { Content = "Run", MinWidth = 90 };
        go.Classes.Add("primary");
        iterationsBox = iterations;
        controls.Children.Add(Kit.Text("Iterations", 13)); controls.Children.Add(iterations);
        controls.Children.Add(Kit.Text("Delay, ms", 13)); controls.Children.Add(delay);
        controls.Children.Add(go);
        controls.Children.Add(summary);
        head.Children.Add(controls);
        // Data: a CSV or JSON file, one row per iteration (pm.iterationData, {{column}})
        var dataRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        var pick = Kit.Button("Select File…", Icons.File, null, "CSV or JSON array of objects: one row per iteration");
        pick.Name = "runnerDataPick";
        pick.Click += async (_, _) =>
        {
            if (TopLevel.GetTopLevel(this) is not { } top) return;
            var files = await top.StorageProvider.OpenFilePickerAsync(new Avalonia.Platform.Storage.FilePickerOpenOptions
            {
                AllowMultiple = false, Title = "Data file for the run",
                FileTypeFilter = [new("CSV or JSON") { Patterns = ["*.csv", "*.json"] }],
            });
            if (files.Count > 0 && Avalonia.Platform.Storage.StorageProviderExtensions.TryGetLocalPath(files[0]) is { } path) LoadData(path);
        };
        clearData = Kit.Button("Clear", null, "ghost", "Run without a data file", () => { Data = null; ShowData(); });
        dataRow.Children.Add(Kit.Text("Data", 13)); dataRow.Children.Add(pick); dataRow.Children.Add(dataName); dataRow.Children.Add(clearData);
        dataRow.IsVisible = dataPreview.IsVisible = Feature.IsOn(Feature.RunnerData);   // Settings → Features
        head.Children.Add(dataRow);
        head.Children.Add(dataPreview);
        ShowData();
        DockPanel.SetDock(head, Dock.Top);
        Children.Add(head);
        var card = Kit.Card(results);
        card.VerticalAlignment = VerticalAlignment.Top;
        card.IsVisible = false;
        results.Children.CollectionChanged += (_, _) => card.IsVisible = results.Children.Count > 0;
        Children.Add(new ScrollViewer { Content = card });

        go.Click += async (_, _) =>
        {
            if (running != null) { running.Cancel(); return; }
            results.Children.Clear();
            running = new CancellationTokenSource();
            go.Content = "Stop";
            var env = s.Workspace.ActiveEnvironment;
            var store = new VariableStore(env?.Dictionary() ?? new(), c.VariableValues(), RequestEnvironment.Dict(s.Workspace.Globals));
            var run = new CollectionRun();
            int passed = 0, failed = 0, errors = 0;
            var sw = System.Diagnostics.Stopwatch.StartNew();
            run.RowDone += r => Avalonia.Threading.Dispatcher.UIThread.Post(() =>
            {
                passed += r.Execution.Passed; failed += r.Execution.Failed; if (r.Execution.Response == null && !r.Execution.Skipped) errors++;
                results.Children.Add(ResultRow(r));
                summary.Text = $"{run.Rows.Count} done · tests {passed} passed, {failed} failed · {errors} errors";
            });
            Log.Info("runner", $"Run: {requests.Count} requests × {iterations.Value}, delay {delay.Value} ms");
            try { await run.Run(s.Workspace, c, requests, (int)(iterations.Value ?? 1), (int)(delay.Value ?? 0), store, running.Token, Data); }
            catch (Exception e) { summary.Text = "Stopped: " + e.Message; }
            if (env != null) RequestEnvironment.Update(env.Values, store.All(VarScope.environment));
            RequestEnvironment.Update(s.Workspace.Globals, store.All(VarScope.globals));
            s.WorkspaceEdited(redraw: false);
            Log.Info("runner", $"Run finished: {run.Rows.Count} requests, tests {passed}/{failed}, {errors} errors, {sw.ElapsedMilliseconds} ms");
            running = null;
            go.Content = "Run";
        };
    }

    /// Reads a data file; iterations become its row count. Errors are shown in place of the preview.
    public void LoadData(string path)
    {
        try
        {
            Data = RunData.Load(path);
            if (iterationsBox != null && Data.Rows.Count > 0) iterationsBox.Value = Data.Rows.Count;
            Log.Info("runner", $"Data file: {Data.Rows.Count} rows, {Data.Columns.Count} columns");
            ShowData();
        }
        catch (Exception e)
        {
            Data = null; ShowData();
            dataPreview.Children.Add(new TextBlock { Text = e.Message, FontSize = 12, Foreground = Kit.Brush("Red"), TextWrapping = TextWrapping.Wrap });
        }
    }

    void ShowData()
    {
        dataPreview.Children.Clear();
        dataName.Text = Data == null ? "No file: every iteration runs without data" : $"{Data.Name} · {Data.Rows.Count} row(s)";
        dataName.Foreground = Kit.Brush(Data == null ? "TextTertiary" : "Text");
        if (clearData != null) clearData.IsVisible = Data != null;
        if (Data == null || Data.Columns.Count == 0) return;
        var cols = Data.Columns.Take(6).ToList();
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions(string.Join(",", Enumerable.Repeat("Auto", cols.Count + 1))) };
        void Cell(string text, int row, int col, bool head)
        {
            var t = new TextBlock { Text = text, FontSize = 11.5, FontWeight = head ? FontWeight.SemiBold : FontWeight.Normal, Margin = new Thickness(0, 2, 16, 2), MaxWidth = 180, TextTrimming = TextTrimming.CharacterEllipsis };
            t.Res(TextBlock.ForegroundProperty, head ? "TextSecondary" : "Text");
            Grid.SetRow(t, row); Grid.SetColumn(t, col);
            grid.Children.Add(t);
        }
        var shown = Math.Min(3, Data.Rows.Count);
        for (int i = 0; i <= shown; i++) grid.RowDefinitions.Add(new RowDefinition(GridLength.Auto));
        Cell("#", 0, 0, true);
        for (int j = 0; j < cols.Count; j++) Cell(cols[j], 0, j + 1, true);
        for (int i = 0; i < shown; i++)
        {
            var text = RunData.Text(Data.Rows[i]);
            Cell((i + 1).ToString(), i + 1, 0, false);
            for (int j = 0; j < cols.Count; j++) Cell(text.GetValueOrDefault(cols[j], ""), i + 1, j + 1, false);
        }
        var card = Kit.Card(grid, 10);
        card.Name = "runnerDataPreview";
        card.HorizontalAlignment = HorizontalAlignment.Left;
        dataPreview.Children.Add(card);
        if (Data.Rows.Count > shown) dataPreview.Children.Add(new TextBlock { Text = $"… and {Data.Rows.Count - shown} more", FontSize = 11.5, Margin = new Thickness(2, 4, 0, 0) }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
    }

    static Control ResultRow(CollectionRun.Row r)
    {
        var ex = r.Execution;
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("40,60,*,Auto,Auto,Auto"), Margin = new Thickness(12, 6) };
        g.Children.Add(new TextBlock { Text = "#" + (r.Iteration + 1), FontSize = 11.5 }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
        var m = new TextBlock { Text = r.Method.ToUpperInvariant(), FontSize = 10.5, FontWeight = FontWeight.Bold, Foreground = Kit.MethodBrush(r.Method), VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(m, 1); g.Children.Add(m);
        var n = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        n.Children.Add(Kit.Text(r.Name, 13));
        if (r.Data != null) n.Children.Add(new TextBlock { Text = r.Data, FontSize = 11.5, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 280 }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
        Grid.SetColumn(n, 2); g.Children.Add(n);
        var offline = ex.Response == null && NetworkMode.IsOfflineBlock(ex.Error);
        var status = Kit.Pill(ex.Response?.Status.ToString() ?? (ex.Skipped ? "Skipped" : offline ? "Offline" : "Error"),
            offline ? Kit.Brush("Amber") : Kit.StatusBrush(ex.Response?.Status), 10.5);
        status.Margin = new Thickness(8, 0); Grid.SetColumn(status, 3); g.Children.Add(status);
        if (ex.Response is { } res)
        {
            var d = new TextBlock { Text = Kit.DurationText(res.DurationMs), FontSize = 12, FontWeight = FontWeight.SemiBold, Foreground = Kit.DurationBrush(res.DurationMs), Margin = new Thickness(8, 0), VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(d, 4); g.Children.Add(d);
        }
        if (ex.Tests.Count > 0)
        {
            var tests = Kit.Pill($"{ex.Passed}/{ex.Tests.Count}", Kit.Brush(ex.Failed > 0 ? "Red" : "Green"), 10.5);
            Grid.SetColumn(tests, 5); g.Children.Add(tests);
        }
        if (ex.Error != null) ToolTip.SetTip(g, ex.Error);
        return new Border { Child = g, BorderThickness = new Thickness(0, 0, 0, 1) }.Res(Border.BorderBrushProperty, "Border");
    }
}
