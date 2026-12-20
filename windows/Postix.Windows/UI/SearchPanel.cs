using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Postix.Core;

namespace Postix.UI;

/// Ctrl+K: one field over collections, environments, history and response bodies (as ⌘K on the Mac).
public sealed class SearchPanel : Grid
{
    readonly AppState s;
    readonly MainWindow w;
    public TextBox Field { get; } = new() { Watermark = "Search requests, folders, environments, history, responses…", FontSize = 15, BorderThickness = new Thickness(0), Background = Brushes.Transparent };
    readonly StackPanel list = new();
    readonly ScrollViewer scroll;
    readonly Border results;
    readonly TextBlock spinner = new() { Text = "…", FontSize = 13, VerticalAlignment = VerticalAlignment.Center, IsVisible = false };
    public Search.Result Result { get; private set; } = new();
    public int Selection { get; private set; }
    int generation;
    IDisposable? debounce;
    public event Action? Closed;

    public SearchPanel(AppState state, MainWindow window)
    {
        s = state; w = window;
        var backdrop = new Border { Background = new SolidColorBrush(Colors.Black, 0.18) };
        backdrop.PointerPressed += (_, e) => { Close(); e.Handled = true; };
        Children.Add(backdrop);

        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto,Auto"), Height = 50, Margin = new Thickness(16, 0) };
        var icon = Kit.Icon(Icons.Search, 16); icon.Res(PathIcon.ForegroundProperty, "TextSecondary"); icon.Margin = new Thickness(0, 0, 10, 0);
        head.Children.Add(icon);
        Field.Classes.Add("url");
        Field.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(Field, 1); head.Children.Add(Field);
        spinner.Res(TextBlock.ForegroundProperty, "TextTertiary");
        Grid.SetColumn(spinner, 2); head.Children.Add(spinner);
        var esc = new Border { CornerRadius = new CornerRadius(4), BorderThickness = new Thickness(1), Padding = new Thickness(5, 1), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0),
            Child = new TextBlock { Text = "esc", FontSize = 10.5 }.Res(TextBlock.ForegroundProperty, "TextTertiary") }.Res(Border.BorderBrushProperty, "Border");
        Grid.SetColumn(esc, 3); head.Children.Add(esc);

        scroll = new ScrollViewer { Content = list, MaxHeight = 430, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        results = new Border { BorderThickness = new Thickness(0, 1, 0, 0), Child = scroll, IsVisible = false }.Res(Border.BorderBrushProperty, "Border");
        var card = new Border
        {
            Width = 660, CornerRadius = new CornerRadius(12), BorderThickness = new Thickness(1), ClipToBounds = true,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 72, 0, 0),
            BoxShadow = BoxShadows.Parse("0 10 24 0 #38000000"),
            Child = new StackPanel { Children = { head, results } },
        }.Res(Border.BackgroundProperty, "Surface").Res(Border.BorderBrushProperty, "BorderStrong");
        card.PointerPressed += (_, e) => e.Handled = true;
        Children.Add(card);

        Field.TextChanged += (_, _) => Schedule();
        Field.AddHandler(KeyDownEvent, (_, e) =>
        {
            switch (e.Key)
            {
                case Key.Down: Move(1); e.Handled = true; break;
                case Key.Up: Move(-1); e.Handled = true; break;
                case Key.Enter: OpenSelected(); e.Handled = true; break;
                case Key.Escape: Close(); e.Handled = true; break;
            }
        }, Avalonia.Interactivity.RoutingStrategies.Tunnel);
        AttachedToVisualTree += (_, _) => Dispatcher.UIThread.Post(() => Field.Focus(), DispatcherPriority.Input);
    }

    public void Close() => Closed?.Invoke();

    void Move(int d)
    {
        if (Result.Hits.Count == 0) return;
        Selection = Math.Clamp(Selection + d, 0, Result.Hits.Count - 1);
        Render();
    }

    public void OpenSelected()
    {
        if (Selection < 0 || Selection >= Result.Hits.Count) return;
        var target = Result.Hits[Selection].Target;
        Close();
        s.OpenSearchTarget(target, w);
    }

    /// Runs off the UI thread, a moment after typing stops; a newer query cancels the older one.
    void Schedule()
    {
        var q = Field.Text ?? "";
        if (q == searchedNow) { searchedNow = null; return; }   // SearchNow already did it
        var gen = ++generation;
        if (q.Trim().Length == 0) { Result = new(); Selection = 0; spinner.IsVisible = false; Render(); return; }
        spinner.IsVisible = true;
        debounce?.Dispose();
        debounce = DispatcherTimer.RunOnce(() =>
        {
            if (gen != generation) return;
            var ws = s.Workspace; var hist = s.History.ToList();
            Task.Run(() => Search.Run(q, ws, hist, () => gen != Volatile.Read(ref generation))).ContinueWith(t =>
                Dispatcher.UIThread.Post(() =>
                {
                    if (gen != generation || t.IsFaulted) return;
                    Result = t.Result; Selection = 0; spinner.IsVisible = false; Render();
                }));
        }, TimeSpan.FromMilliseconds(90));
    }

    /// For the UI check: search now, on this thread.
    string? searchedNow;

    public void SearchNow(string q)
    {
        generation++;
        searchedNow = q;
        Field.Text = q;
        debounce?.Dispose();
        generation++;
        Result = Search.Run(q, s.Workspace, s.History); Selection = 0; spinner.IsVisible = false;
        Render();
    }

    void Render()
    {
        list.Children.Clear();
        var q = (Field.Text ?? "").Trim();
        results.IsVisible = q.Length > 0;
        if (q.Length == 0) return;
        if (Result.IsEmpty)
        {
            if (!spinner.IsVisible)
                list.Children.Add(new TextBlock { Text = $"Nothing found for “{q}”", HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 26) }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
            return;
        }
        Control? selectedRow = null;
        for (int i = 0; i < Result.Hits.Count; i++)
        {
            var hit = Result.Hits[i];
            if (i == 0 || Result.Hits[i - 1].Section != hit.Section) list.Children.Add(Header(hit.Section));
            var row = Row(hit, i == Selection);
            var index = i;
            row.PointerPressed += (_, e) => { Selection = index; OpenSelected(); e.Handled = true; };
            list.Children.Add(row);
            if (i == Selection) selectedRow = row;
        }
        list.Children.Add(new Border { Height = 6 });
        if (selectedRow != null) Dispatcher.UIThread.Post(() => selectedRow.BringIntoView(), DispatcherPriority.Background);
    }

    Control Header(Search.Section sec)
    {
        var total = Result.Totals.GetValueOrDefault(sec);
        var shown = Result.Hits.Count(h => h.Section == sec);
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), Margin = new Thickness(16, 10, 16, 4) };
        g.Children.Add(new TextBlock { Text = Search.Title(sec).ToUpperInvariant(), FontSize = 10.5, FontWeight = FontWeight.SemiBold, LetterSpacing = 0.4 }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
        if (total > shown)
        {
            var more = new TextBlock { Text = $"{shown} of {total} — refine the search", FontSize = 10.5 }.Res(TextBlock.ForegroundProperty, "TextTertiary");
            Grid.SetColumn(more, 1); g.Children.Add(more);
        }
        return g;
    }

    static TextBlock Marked(string text, int start, int length, double size, bool mono, bool secondary)
    {
        var tb = new TextBlock { FontSize = size, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
        if (mono) tb.FontFamily = (FontFamily)Application.Current!.FindResource("Mono")!;
        if (secondary) tb.Res(TextBlock.ForegroundProperty, "TextSecondary");
        if (start < 0 || start + length > text.Length) { tb.Text = text; return tb; }
        tb.Inlines = new InlineCollection
        {
            new Run(text[..start]),
            new Run(text.Substring(start, length)) { FontWeight = FontWeight.Bold, Foreground = Kit.Brush("Accent") },
            new Run(text[(start + length)..]),
        };
        return tb;
    }

    Control Row(Search.Hit hit, bool selected)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("44,*,Auto"), Margin = new Thickness(16, 7) };
        Control badge = hit.Method != null
            ? new TextBlock { Text = hit.Method.Length > 6 ? hit.Method[..6] : hit.Method, FontSize = 10, FontWeight = FontWeight.Bold, Foreground = Kit.MethodBrush(hit.Method), VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 3, 0, 0) }
            : new PathIcon { Data = Geometry.Parse(hit.Section switch { Search.Section.Collections => Icons.Folder, Search.Section.Environments => Icons.Environments, Search.Section.History => Icons.History, _ => Icons.Code }), Width = 12, Height = 12, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 3, 0, 0) }.Res(PathIcon.ForegroundProperty, "TextSecondary");
        g.Children.Add(badge);
        var text = new StackPanel { Spacing = 2 };
        var line1 = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        line1.Children.Add(Marked(hit.Title, hit.Snippet == null ? hit.MatchStart : -1, hit.MatchLength, 13, false, false));
        if (hit.Subtitle.Length > 0) line1.Children.Add(new TextBlock { Text = hit.Subtitle, FontSize = 11, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
        text.Children.Add(line1);
        if (hit.Snippet is { } snip)
        {
            var line2 = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            line2.Children.Add(new Border { CornerRadius = new CornerRadius(3), Padding = new Thickness(4, 0), VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock { Text = hit.Field, FontSize = 9.5, FontWeight = FontWeight.SemiBold }.Res(TextBlock.ForegroundProperty, "TextTertiary") }.Res(Border.BackgroundProperty, "SurfaceAlt"));
            line2.Children.Add(Marked(snip, hit.MatchStart, hit.MatchLength, 11.5, true, true));
            text.Children.Add(line2);
        }
        Grid.SetColumn(text, 1); g.Children.Add(text);
        if (selected)
        {
            var enter = new TextBlock { Text = "↵", FontSize = 12, VerticalAlignment = VerticalAlignment.Center }.Res(TextBlock.ForegroundProperty, "TextTertiary");
            Grid.SetColumn(enter, 2); g.Children.Add(enter);
        }
        var b = new Border { Child = g, Cursor = new Cursor(StandardCursorType.Hand), Tag = hit };
        if (selected) b.Res(Border.BackgroundProperty, "Selected"); else b.Background = Brushes.Transparent;
        return b;
    }
}
