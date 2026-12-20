using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Postix.Core;

namespace Postix.UI;

/// "Compare with…": this tab's response (now) against the previous one, an example or a history item (was).
public sealed class CompareWindow : Window
{
    readonly AppState s;
    readonly Tab t;
    public List<CompareSource> Sources { get; }
    public ComboBox Picker { get; } = new() { MaxWidth = 420, MinWidth = 260 };
    public string Mode { get; private set; } = "Fields";
    bool allHeaders;
    public ResponseDiff.Result? Diff { get; private set; }
    readonly ContentControl summary = new();
    readonly ContentControl content = new();

    public CompareWindow(AppState state, Tab tab)
    {
        s = state; t = tab;
        Title = "Compare responses";
        Width = 860; Height = 600; MinWidth = 640; MinHeight = 400;
        WindowStartupLocation = WindowStartupLocation.CenterOwner; ShowInTaskbar = false;
        Sources = s.CompareSources(t);
        var root = new DockPanel();
        root.Res(DockPanel.BackgroundProperty, "Page");

        var top = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto"), Margin = new Thickness(16, 12) };
        top.Children.Add(Kit.Text("Compare responses", 15, FontWeight.SemiBold));
        if (Sources.Count > 0)
        {
            var was = Kit.Text("Was:", 13, cls: "secondary"); was.Margin = new Thickness(0, 0, 8, 0);
            Grid.SetColumn(was, 1); top.Children.Add(was);
            Picker.ItemsSource = Sources.Select(x => $"{x.Title} — {x.Detail}").ToList();
            Picker.SelectedIndex = 0;
            Picker.SelectionChanged += (_, _) => Recompute();
            Grid.SetColumn(Picker, 2); top.Children.Add(Picker);
        }
        DockPanel.SetDock(top, Dock.Top);
        root.Children.Add(top);
        var line = Kit.HLine(); DockPanel.SetDock(line, Dock.Top); root.Children.Add(line);

        var bottom = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), Margin = new Thickness(12) };
        var legend = new TextBlock { FontSize = 11.5, VerticalAlignment = VerticalAlignment.Center };
        legend.Inlines = new Avalonia.Controls.Documents.InlineCollection
        {
            new Avalonia.Controls.Documents.Run("Was") { Foreground = Kit.Brush("Red") },
            new Avalonia.Controls.Documents.Run(" — the picked response, ") { Foreground = Kit.Brush("TextSecondary") },
            new Avalonia.Controls.Documents.Run("now") { Foreground = Kit.Brush("Green") },
            new Avalonia.Controls.Documents.Run(" — this tab's response") { Foreground = Kit.Brush("TextSecondary") },
        };
        bottom.Children.Add(legend);
        var done = Kit.Button("Done", cls: "primary", click: Close);
        done.IsDefault = true; done.IsCancel = true;
        Grid.SetColumn(done, 1); bottom.Children.Add(done);
        var bottomHost = new Border { Child = bottom, BorderThickness = new Thickness(0, 1, 0, 0) }.Res(Border.BorderBrushProperty, "Border");
        DockPanel.SetDock(bottomHost, Dock.Bottom);
        root.Children.Add(bottomHost);

        if (Sources.Count == 0)
            root.Children.Add(Empty("Nothing to compare with yet", "Send the request again, save an example, or send it from history — then compare."));
        else
        {
            var body = new DockPanel();
            var sumHost = new Border { Child = summary, BorderThickness = new Thickness(0, 0, 0, 1) }.Res(Border.BorderBrushProperty, "Border");
            DockPanel.SetDock(sumHost, Dock.Top);
            body.Children.Add(sumHost);
            body.Children.Add(content);
            root.Children.Add(body);
        }
        Content = root;
        Recompute();
    }

    public void Pick(int index) { Picker.SelectedIndex = index; Recompute(); }
    public void ShowMode(string mode) { Mode = mode; Render(); }

    void Recompute()
    {
        if (t.Execution?.Response is not { } now || Picker.SelectedIndex < 0 || Picker.SelectedIndex >= Sources.Count) { Diff = null; return; }
        Diff = ResponseDiff.Compare(Sources[Picker.SelectedIndex].Response, now, allHeaders);
        if (Diff.Fields == null && Mode == "Fields") Mode = "Lines";
        Render();
    }

    void Render()
    {
        if (Diff is not { } d) return;
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), Margin = new Thickness(16, 10) };
        var pills = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        if (d.Identical)
        {
            pills.Children.Add(Kit.Pill("Identical", Kit.Brush("Green")));
            pills.Children.Add(Kit.Text(allHeaders ? "Status, headers and body are the same." : "Status, headers and body are the same (changing headers like Date are left out).", 12, cls: "secondary"));
        }
        else
        {
            if (d.Status is { } st) pills.Children.Add(Kit.Pill($"Status {st.Old} → {st.New}", Kit.Brush("Amber")));
            if (d.Fields is { } f) pills.Children.Add(Kit.Pill($"{f.Count} field{(f.Count == 1 ? "" : "s")} changed", Kit.Brush(f.Count == 0 ? "TextSecondary" : "Accent")));
            pills.Children.Add(Kit.Pill($"{d.Headers.Count} header{(d.Headers.Count == 1 ? "" : "s")}", Kit.Brush(d.Headers.Count == 0 ? "TextSecondary" : "Accent")));
            int added = d.Lines.Count(l => l.Op == ResponseDiff.Op.Added), removed = d.Lines.Count(l => l.Op == ResponseDiff.Op.Removed);
            if (added + removed > 0) pills.Children.Add(Kit.Pill($"+{added} −{removed} lines", Kit.Brush("TextSecondary")));
        }
        row.Children.Add(pills);
        var modes = Kit.Sections(new[] { ("Fields", (string?)null), ("Lines", null), ("Headers", null) }, Mode, m => ShowMode(m));
        Grid.SetColumn(modes, 1); row.Children.Add(modes);
        summary.Content = row;

        content.Content = Mode switch
        {
            "Fields" => d.Fields is { } fields
                ? fields.Count == 0 ? Empty("No field changed", "The two JSON bodies hold the same values.") : Changes(fields)
                : Empty("Not JSON", "Field comparison needs JSON on both sides — see Lines."),
            "Lines" => d.LinesTooLarge ? Empty("Too large to compare line by line", $"Over {ResponseDiff.MaxLines} lines. The bodies differ.") : LinesView(d.Lines),
            _ => HeadersView(d),
        };
    }

    Control HeadersView(ResponseDiff.Result d)
    {
        var dock = new DockPanel();
        var box = new CheckBox { Content = "Include headers that change on every call (Date, ETag, request ids…)", IsChecked = allHeaders, FontSize = 11.5, Margin = new Thickness(16, 6) };
        box.IsCheckedChanged += (_, _) => { allHeaders = box.IsChecked == true; Recompute(); };
        DockPanel.SetDock(box, Dock.Top);
        dock.Children.Add(box);
        dock.Children.Add(d.Headers.Count == 0 ? Empty("Headers are the same", "") : Changes(d.Headers));
        return dock;
    }

    static FontFamily Mono => (FontFamily)Application.Current!.FindResource("Mono")!;

    Control Changes(List<ResponseDiff.Change> changes)
    {
        var list = new StackPanel();
        foreach (var c in changes)
        {
            var g = new Grid { ColumnDefinitions = new ColumnDefinitions("20,260,*"), Margin = new Thickness(16, 6) };
            var sign = c.Kind switch { ResponseDiff.Kind.Added => "+", ResponseDiff.Kind.Removed => "−", _ => "~" };
            var color = Kit.Brush(c.Kind switch { ResponseDiff.Kind.Added => "Green", ResponseDiff.Kind.Removed => "Red", _ => "Amber" });
            g.Children.Add(new TextBlock { Text = sign, FontFamily = Mono, FontSize = 13, FontWeight = FontWeight.Bold, Foreground = color });
            var path = new SelectableTextBlock { Text = c.Path, FontFamily = Mono, FontSize = 12, FontWeight = FontWeight.Medium, TextWrapping = TextWrapping.Wrap, MaxLines = 2 };
            Grid.SetColumn(path, 1); g.Children.Add(path);
            var values = new StackPanel { Spacing = 2 };
            if (c.Old != null) values.Children.Add(new SelectableTextBlock { Text = c.Old, FontFamily = Mono, FontSize = 12, Foreground = Kit.Brush("Red"), TextWrapping = TextWrapping.Wrap, MaxLines = 4, TextDecorations = c.Kind == ResponseDiff.Kind.Changed ? TextDecorations.Strikethrough : null });
            if (c.New != null) values.Children.Add(new SelectableTextBlock { Text = c.New, FontFamily = Mono, FontSize = 12, Foreground = Kit.Brush("Green"), TextWrapping = TextWrapping.Wrap, MaxLines = 4 });
            Grid.SetColumn(values, 2); g.Children.Add(values);
            list.Children.Add(new Border { Child = g, BorderThickness = new Thickness(0, 0, 0, 1) }.Res(Border.BorderBrushProperty, "Border"));
        }
        var host = new ScrollViewer { Content = list, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        return new Border { Child = host }.Res(Border.BackgroundProperty, "Surface");
    }

    /// Unified diff; runs of more than five unchanged lines fold into one row (3 lines of context kept).
    Control LinesView(List<ResponseDiff.Line> lines)
    {
        const int context = 3;
        var keep = new bool[lines.Count];
        for (int i = 0; i < lines.Count; i++)
            if (lines[i].Op != ResponseDiff.Op.Same)
                for (int j = Math.Max(0, i - context); j <= Math.Min(lines.Count - 1, i + context); j++) keep[j] = true;
        var list = new StackPanel();
        var shown = new HashSet<int>();
        void Build()
        {
            list.Children.Clear();
            int i = 0;
            while (i < lines.Count)
            {
                if (keep[i] || shown.Contains(i)) { list.Children.Add(LineRow(lines[i])); i++; continue; }
                int j = i;
                while (j < lines.Count && !keep[j] && !shown.Contains(j)) j++;
                if (j - i < 6) { for (int k = i; k < j; k++) list.Children.Add(LineRow(lines[k])); }
                else
                {
                    int start = i, count = j - i;
                    var fold = new Button { Content = new TextBlock { Text = $"⋯ {count} unchanged lines", FontSize = 11 }.Res(TextBlock.ForegroundProperty, "TextSecondary"),
                        HorizontalAlignment = HorizontalAlignment.Stretch, Padding = new Thickness(90, 3, 0, 3), CornerRadius = new CornerRadius(0) };
                    fold.Classes.Add("ghost");
                    fold.Res(Button.BackgroundProperty, "SurfaceAlt");
                    fold.Click += (_, _) => { for (int k = start; k < start + count; k++) shown.Add(k); Build(); };
                    list.Children.Add(fold);
                }
                i = j;
            }
        }
        Build();
        return new Border { Child = new ScrollViewer { Content = list, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto } }.Res(Border.BackgroundProperty, "Surface");
    }

    static Control LineRow(ResponseDiff.Line l)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("38,38,18,*") };
        TextBlock N(string text, int col)
        {
            var tb = new TextBlock { Text = text, FontFamily = Mono, FontSize = 12, TextAlignment = TextAlignment.Right }.Res(TextBlock.ForegroundProperty, "TextTertiary");
            Grid.SetColumn(tb, col); g.Children.Add(tb);
            return tb;
        }
        N(l.OldNumber?.ToString() ?? "", 0);
        N(l.NewNumber?.ToString() ?? "", 1);
        var sign = new TextBlock { Text = l.Op == ResponseDiff.Op.Added ? "+" : l.Op == ResponseDiff.Op.Removed ? "−" : " ", FontFamily = Mono, FontSize = 12, TextAlignment = TextAlignment.Center,
            Foreground = Kit.Brush(l.Op == ResponseDiff.Op.Added ? "Green" : l.Op == ResponseDiff.Op.Removed ? "Red" : "TextTertiary") };
        Grid.SetColumn(sign, 2); g.Children.Add(sign);
        var text = new SelectableTextBlock { Text = l.Text.Length == 0 ? " " : l.Text, FontFamily = Mono, FontSize = 12 };
        Grid.SetColumn(text, 3); g.Children.Add(text);
        var b = new Border { Child = g, Padding = new Thickness(0, 1) };
        if (l.Op != ResponseDiff.Op.Same && Kit.Brush(l.Op == ResponseDiff.Op.Added ? "Green" : "Red") is ISolidColorBrush c) b.Background = new SolidColorBrush(c.Color, 0.12);
        return b;
    }

    static Control Empty(string title, string text)
    {
        var p = new StackPanel { Spacing = 6, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(24) };
        p.Children.Add(new TextBlock { Text = title, FontSize = 13, FontWeight = FontWeight.SemiBold, HorizontalAlignment = HorizontalAlignment.Center });
        if (text.Length > 0) p.Children.Add(new TextBlock { Text = text, FontSize = 12, TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap, MaxWidth = 480 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        return p;
    }
}
