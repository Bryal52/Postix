using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Controls.Templates;
using Avalonia.Media;

namespace Postix.UI;

/// Read-only code for big texts: only the lines on screen exist, each coloured on its own (JSON).
/// Small texts keep the single selectable block (`Kit.Highlighted`): a text with thousands of coloured runs
/// in one block takes seconds to lay out, a list of lines takes milliseconds.
public sealed class CodeView : Border
{
    /// Lines longer than this are cut on screen ("Copy" still takes all of it).
    public const int MaxLineLength = 4_000;

    public static bool IsBig(string text)
    {
        if (text.Length > 40_000) return true;
        int lines = 0;
        foreach (var c in text) if (c == '\n' && ++lines > 400) return true;
        return false;
    }

    /// The control for a code text: a selectable block when small, a virtualized list of lines when big.
    /// `scroll` wraps the small block in its own scroll viewer (the big view always scrolls itself).
    public static Control For(string text, bool json, Thickness padding, bool scroll = true)
    {
        if (!IsBig(text))
        {
            var tb = Kit.Highlighted(text, json);
            tb.Margin = padding;
            return scroll ? new ScrollViewer { Content = tb, HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled } : tb;
        }
        return new CodeView(text, json) { Padding = padding };
    }

    readonly string[] lines;
    readonly bool json;
    public int LineCount => lines.Length;

    public CodeView(string text, bool json)
    {
        this.json = json;
        lines = text.Split('\n');
        var items = new ItemsControl
        {
            ItemsSource = Enumerable.Range(0, lines.Length).ToArray(),
            ItemsPanel = new FuncTemplate<Panel?>(() => new VirtualizingStackPanel()),
            ItemTemplate = new FuncDataTemplate<int>((i, _) => Line(i), supportsRecycling: false),
        };
        Child = new ScrollViewer
        {
            Content = items,
            HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Auto,
        };
    }

    Control Line(int i)
    {
        var line = i < lines.Length ? lines[i].TrimEnd('\r') : "";
        var cut = line.Length > MaxLineLength;
        if (cut) line = line[..MaxLineLength];
        var tb = new SelectableTextBlock
        {
            FontFamily = (FontFamily)Application.Current!.FindResource("Mono")!, FontSize = 12.5,
            TextWrapping = TextWrapping.NoWrap, MinHeight = 17,
        };
        if (!json && !cut) { tb.Text = line.Length == 0 ? " " : line; return tb; }
        var inlines = new InlineCollection();
        if (json) foreach (var (part, brush) in Kit.JsonTokens(line)) inlines.Add(brush == null ? new Run(part) : new Run(part) { Foreground = brush });
        else inlines.Add(new Run(line));
        if (cut) inlines.Add(new Run($" … ({lines[i].Length - MaxLineLength:N0} more characters; Copy takes all)") { Foreground = Kit.Brush("TextTertiary") });
        if (inlines.Count == 0) inlines.Add(new Run(" "));
        tb.Inlines = inlines;
        return tb;
    }
}
