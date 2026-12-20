using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Styling;
using Avalonia.Threading;
using Postix.Core;

namespace Postix.UI;

/// Icons (Material Design paths) and small builders, so every view is made of the same parts.
public static class Icons
{
    public const string Collections = "M12,18.54L19.37,12.8L21,14.07L12,21.07L3,14.07L4.62,12.81L12,18.54M12,16L3,9L12,2L21,9L12,16M12,4.53L6.26,9L12,13.47L17.74,9L12,4.53Z";
    public const string Environments = "M3,17V19H9V17H3M3,5V7H13V5H3M13,21V19H21V17H13V15H11V21H13M7,9V11H3V13H7V15H9V9H7M21,13V11H11V13H21M15,9H17V7H21V5H17V3H15V9Z";
    public const string History = "M13.5,8H12V13L16.28,15.54L17,14.33L13.5,12.25V8M13,3A9,9 0 0,0 4,12H1L4.96,16.03L9,12H6A7,7 0 0,1 13,5A7,7 0 0,1 20,12A7,7 0 0,1 13,19C11.07,19 9.32,18.21 8.06,16.94L6.64,18.36C8.27,20 10.5,21 13,21A9,9 0 0,0 22,12A9,9 0 0,0 13,3";
    public const string Theme = "M12,2A10,10 0 0,0 2,12A10,10 0 0,0 12,22A10,10 0 0,0 22,12A10,10 0 0,0 12,2M12,4A8,8 0 0,1 20,12A8,8 0 0,1 12,20V4Z";
    public const string Copy = "M19,21H8V7H19M19,5H8A2,2 0 0,0 6,7V21A2,2 0 0,0 8,23H19A2,2 0 0,0 21,21V7A2,2 0 0,0 19,5M16,1H4A2,2 0 0,0 2,3V17H4V3H16V1Z";
    public const string Send = "M2,21L23,12L2,3V10L17,12L2,14V21Z";
    public const string Plus = "M19,13H13V19H11V13H5V11H11V5H13V11H19V13Z";
    public const string Close = "M19,6.41L17.59,5L12,10.59L6.41,5L5,6.41L10.59,12L5,17.59L6.41,19L12,13.41L17.59,19L19,17.59L13.41,12L19,6.41Z";
    public const string Folder = "M10,4H4C2.89,4 2,4.89 2,6V18A2,2 0 0,0 4,20H20A2,2 0 0,0 22,18V8C22,6.89 21.1,6 20,6H12L10,4Z";
    public const string Import = "M2 12H4V17H20V12H22V17C22 18.11 21.11 19 20 19H4C2.9 19 2 18.11 2 17V12M12 15L17.55 9.54L16.13 8.13L13 11.25V2H11V11.25L7.88 8.13L6.46 9.55L12 15Z";
    public const string Eye = "M12,9A3,3 0 0,0 9,12A3,3 0 0,0 12,15A3,3 0 0,0 15,12A3,3 0 0,0 12,9M12,17A5,5 0 0,1 7,12A5,5 0 0,1 12,7A5,5 0 0,1 17,12A5,5 0 0,1 12,17M12,4.5C7,4.5 2.73,7.61 1,12C2.73,16.39 7,19.5 12,19.5C17,19.5 21.27,16.39 23,12C21.27,7.61 17,4.5 12,4.5Z";
    public const string Play = "M8,5.14V19.14L19,12.14L8,5.14Z";
    public const string Save = "M17 3H5C3.89 3 3 3.9 3 5V19C3 20.1 3.89 21 5 21H19C20.1 21 21 20.1 21 19V7L17 3M19 19H5V5H16.17L19 7.83V19M12 12C10.34 12 9 13.34 9 15S10.34 18 12 18 15 16.34 15 15 13.66 12 12 12M6 6H15V10H6V6Z";
    public const string Code = "M14.6,16.6L19.2,12L14.6,7.4L16,6L22,12L16,18L14.6,16.6M9.4,16.6L4.8,12L9.4,7.4L8,6L2,12L8,18L9.4,16.6Z";
    public const string Check = "M21,7L9,19L3.5,13.5L4.91,12.09L9,16.17L19.59,5.59L21,7Z";
    public const string Dots = "M16,12A2,2 0 0,1 18,10A2,2 0 0,1 20,12A2,2 0 0,1 18,14A2,2 0 0,1 16,12M10,12A2,2 0 0,1 12,10A2,2 0 0,1 14,12A2,2 0 0,1 12,14A2,2 0 0,1 10,12M4,12A2,2 0 0,1 6,10A2,2 0 0,1 8,12A2,2 0 0,1 6,14A2,2 0 0,1 4,12Z";
    public const string ChevronRight = "M8.59,16.58L13.17,12L8.59,7.41L10,6L16,12L10,18L8.59,16.58Z";
    public const string ChevronDown = "M7.41,8.58L12,13.17L16.59,8.58L18,10L12,16L6,10L7.41,8.58Z";
    public const string Search = "M9.5,3A6.5,6.5 0 0,1 16,9.5C16,11.11 15.41,12.59 14.44,13.73L14.71,14H15.5L20.5,19L19,20.5L14,15.5V14.71L13.73,14.44C12.59,15.41 11.11,16 9.5,16A6.5,6.5 0 0,1 3,9.5A6.5,6.5 0 0,1 9.5,3M9.5,5C7,5 5,7 5,9.5C5,12 7,14 9.5,14C12,14 14,12 14,9.5C14,7 12,5 9.5,5Z";
    public const string Settings = "M12,15.5A3.5,3.5 0 0,1 8.5,12A3.5,3.5 0 0,1 12,8.5A3.5,3.5 0 0,1 15.5,12A3.5,3.5 0 0,1 12,15.5M19.43,12.97C19.47,12.65 19.5,12.33 19.5,12C19.5,11.67 19.47,11.34 19.43,11L21.54,9.37C21.73,9.22 21.78,8.95 21.66,8.73L19.66,5.27C19.54,5.05 19.27,4.96 19.05,5.05L16.56,6.05C16.04,5.66 15.5,5.32 14.87,5.07L14.5,2.42C14.46,2.18 14.25,2 14,2H10C9.75,2 9.54,2.18 9.5,2.42L9.13,5.07C8.5,5.32 7.96,5.66 7.44,6.05L4.95,5.05C4.73,4.96 4.46,5.05 4.34,5.27L2.34,8.73C2.21,8.95 2.27,9.22 2.46,9.37L4.57,11C4.53,11.34 4.5,11.67 4.5,12C4.5,12.33 4.53,12.65 4.57,12.97L2.46,14.63C2.27,14.78 2.21,15.05 2.34,15.27L4.34,18.73C4.46,18.95 4.73,19.03 4.95,18.95L7.44,17.94C7.96,18.34 8.5,18.68 9.13,18.93L9.5,21.58C9.54,21.82 9.75,22 10,22H14C14.25,22 14.46,21.82 14.5,21.58L14.87,18.93C15.5,18.67 16.04,18.34 16.56,17.94L19.05,18.95C19.27,19.03 19.54,18.95 19.66,18.73L21.66,15.27C21.78,15.05 21.73,14.78 21.54,14.63L19.43,12.97Z";
    public const string Lock = "M12,17A2,2 0 0,0 14,15C14,13.89 13.1,13 12,13A2,2 0 0,0 10,15A2,2 0 0,0 12,17M18,8A2,2 0 0,1 20,10V20A2,2 0 0,1 18,22H6A2,2 0 0,1 4,20V10C4,8.89 4.9,8 6,8H7V6A5,5 0 0,1 12,1A5,5 0 0,1 17,6V8H18M12,3A3,3 0 0,0 9,6V8H15V6A3,3 0 0,0 12,3Z";
    public const string Export = "M14,2H6C4.89,2 4,2.9 4,4V20C4,21.1 4.89,22 6,22H18C19.1,22 20,21.1 20,20V8L14,2M18,20H6V4H13V9H18V20M12,19L8,15H10.5V12H13.5V15H16L12,19Z";
    public const string Example = "M9,22A1,1 0 0,1 8,21V18H4A2,2 0 0,1 2,16V4C2,2.89 2.9,2 4,2H20A2,2 0 0,1 22,4V16A2,2 0 0,1 20,18H13.9L10.2,21.71C10,21.9 9.75,22 9.5,22V22H9M10,16V19.08L13.08,16H20V4H4V16H10M6,7H18V9H6V7M6,11H15V13H6V11Z";
    public const string Server = "M4,1H20A1,1 0 0,1 21,2V6A1,1 0 0,1 20,7H4A1,1 0 0,1 3,6V2A1,1 0 0,1 4,1M4,9H20A1,1 0 0,1 21,10V14A1,1 0 0,1 20,15H4A1,1 0 0,1 3,14V10A1,1 0 0,1 4,9M4,17H20A1,1 0 0,1 21,18V22A1,1 0 0,1 20,23H4A1,1 0 0,1 3,22V18A1,1 0 0,1 4,17M9,5H10V3H9V5M9,13H10V11H9V13M9,21H10V19H9V21M5,3V5H7V3H5M5,11V13H7V11H5M5,19V21H7V19H5Z";
    public const string Stop = "M18,18H6V6H18V18Z";
    public const string Certificate = "M13,21L15,20L17,21V14H13M17,9V7L15,8L13,7V9L11,10L13,11V13L15,12L17,13V11L19,10M20,3A1,1 0 0,1 21,4V14A1,1 0 0,1 20,15H19V13H19V5H5V19H11V21H4A1,1 0 0,1 3,20V4A1,1 0 0,1 4,3H20M12,10H5V8H12V10M10,14H5V12H10V14M12,18H5V16H12V18Z";
    public const string Web = "M16.36,14C16.44,13.34 16.5,12.68 16.5,12C16.5,11.32 16.44,10.66 16.36,10H19.74C19.9,10.64 20,11.31 20,12C20,12.69 19.9,13.36 19.74,14M14.59,19.56C15.19,18.45 15.65,17.25 15.97,16H18.92C17.96,17.65 16.43,18.93 14.59,19.56M14.34,14H9.66C9.56,13.34 9.5,12.68 9.5,12C9.5,11.32 9.56,10.65 9.66,10H14.34C14.43,10.65 14.5,11.32 14.5,12C14.5,12.68 14.43,13.34 14.34,14M12,19.96C11.17,18.76 10.5,17.43 10.09,16H13.91C13.5,17.43 12.83,18.76 12,19.96M8,8H5.08C6.03,6.34 7.57,5.06 9.4,4.44C8.8,5.55 8.35,6.75 8,8M5.08,16H8C8.35,17.25 8.8,18.45 9.4,19.56C7.57,18.93 6.03,17.65 5.08,16M4.26,14C4.1,13.36 4,12.69 4,12C4,11.31 4.1,10.64 4.26,10H7.64C7.56,10.66 7.5,11.32 7.5,12C7.5,12.68 7.56,13.34 7.64,14M12,4.03C12.83,5.23 13.5,6.57 13.91,8H10.09C10.5,6.57 11.17,5.23 12,4.03M18.92,8H15.97C15.65,6.75 15.19,5.55 14.59,4.44C16.43,5.07 17.96,6.34 18.92,8M12,2C6.47,2 2,6.5 2,12A10,10 0 0,0 12,22A10,10 0 0,0 22,12A10,10 0 0,0 12,2Z";
    public const string Trash = "M19,4H15.5L14.5,3H9.5L8.5,4H5V6H19M6,19A2,2 0 0,0 8,21H16A2,2 0 0,0 18,19V7H6V19Z";
    public const string File = "M13,9V3.5L18.5,9M6,2C4.89,2 4,2.89 4,4V20A2,2 0 0,0 6,22H18A2,2 0 0,0 20,20V8L14,2H6Z";
}

public static class Kit
{
    public static bool IsDark => Application.Current?.ActualThemeVariant == ThemeVariant.Dark;

    /// Binds a property to a theme resource (follows Light/Dark switches).
    public static T Res<T>(this T c, AvaloniaProperty p, string key) where T : Control
    {
        c.Bind(p, c.GetResourceObservable(key));
        return c;
    }

    public static IBrush Brush(string key)
    {
        if (Application.Current != null && Application.Current.TryGetResource(key, Application.Current.ActualThemeVariant, out var v) && v is IBrush b) return b;
        return Brushes.Gray;
    }

    public static PathIcon Icon(string path, double size = 15) => new() { Data = Geometry.Parse(path), Width = size, Height = size };

    public static TextBlock Text(string s, double size = 13, FontWeight weight = FontWeight.Normal, string? cls = null)
    {
        var t = new TextBlock { Text = s, FontSize = size, FontWeight = weight, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
        if (cls != null) t.Classes.Add(cls);
        return t;
    }

    public static Button Button(string? text, string? icon = null, string? cls = null, string? tip = null, Action? click = null)
    {
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        if (icon != null) panel.Children.Add(Icon(icon, 14));
        if (text != null) panel.Children.Add(new TextBlock { Text = text, VerticalAlignment = VerticalAlignment.Center });
        var b = new Button { Content = panel };
        if (cls != null) foreach (var c in cls.Split(' ')) b.Classes.Add(c);
        if (tip != null) ToolTip.SetTip(b, tip);
        if (click != null) b.Click += (_, _) => click();
        return b;
    }

    /// A copy button: the icon turns into a green check for a moment.
    public static Button CopyButton(string tip, Func<string> text)
    {
        var icon = Icon(Icons.Copy, 14);
        var b = new Button { Content = icon };
        b.Classes.Add("ghost");
        ToolTip.SetTip(b, tip);
        b.Click += async (_, _) =>
        {
            var top = TopLevel.GetTopLevel(b);
            if (top?.Clipboard == null) return;
            await top.Clipboard.SetTextAsync(text());
            icon.Data = Geometry.Parse(Icons.Check);
            icon.Foreground = Brush("Green");
            DispatcherTimer.RunOnce(() => { icon.Data = Geometry.Parse(Icons.Copy); icon.ClearValue(PathIcon.ForegroundProperty); }, TimeSpan.FromSeconds(1.2));
        };
        return b;
    }

    public static Border Pill(string text, IBrush color, double size = 11.5)
    {
        var bg = color is ISolidColorBrush s ? new SolidColorBrush(s.Color, 0.14) : (IBrush)Brushes.Transparent;
        return new Border
        {
            Background = bg, CornerRadius = new CornerRadius(5), Padding = new Thickness(7, 2), VerticalAlignment = VerticalAlignment.Center,
            Child = new TextBlock { Text = text, FontSize = size, FontWeight = FontWeight.SemiBold, Foreground = color },
        };
    }

    public static IBrush MethodBrush(string m) => Brush(m.ToUpperInvariant() switch
    {
        "GET" => "Green", "POST" => "Amber", "PUT" => "Blue", "PATCH" => "Purple", "DELETE" => "Red", "GRPC" => "Teal", _ => "TextSecondary",
    });

    public static IBrush StatusBrush(int? code) => Brush(code switch
    {
        null => "Red", >= 200 and < 300 => "Green", >= 300 and < 400 => "Blue", >= 400 and < 500 => "Amber", _ => "Red",
    });

    /// The longer, the redder: a smooth scale, so 300 ms and 400 ms already look different (as on the Mac).
    public static IBrush DurationBrush(double ms) => new SolidColorBrush(DurationColor(ms, IsDark));

    static readonly (double ms, uint light, uint dark)[] Stops =
    {
        (100, 0x1F8A5B, 0x4CC38A), (300, 0x6E9A1E, 0xA9C84A), (600, 0xB86E00, 0xF0B04B), (1200, 0xD2541C, 0xF28A4E), (2500, 0xC4372C, 0xF07167),
    };

    public static Color DurationColor(double ms, bool dark)
    {
        static Color C(uint v) => Color.FromRgb((byte)(v >> 16), (byte)(v >> 8), (byte)v);
        if (ms <= Stops[0].ms) return C(dark ? Stops[0].dark : Stops[0].light);
        for (int i = 1; i < Stops.Length; i++)
        {
            if (ms >= Stops[i].ms) continue;
            var a = C(dark ? Stops[i - 1].dark : Stops[i - 1].light);
            var b = C(dark ? Stops[i].dark : Stops[i].light);
            var t = (ms - Stops[i - 1].ms) / (Stops[i].ms - Stops[i - 1].ms);
            byte L(byte x, byte y) => (byte)Math.Round(x + (y - x) * t);
            return Color.FromRgb(L(a.R, b.R), L(a.G, b.G), L(a.B, b.B));
        }
        return C(dark ? Stops[^1].dark : Stops[^1].light);
    }

    public static string DurationText(double ms) => ms < 10_000 ? FormattableString.Invariant($"{ms:0} ms") : FormattableString.Invariant($"{ms / 1000:0.0} s");

    public static Border Card(Control child, double padding = 0) => new Border
    {
        Child = child, CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Padding = new Thickness(padding),
    }.Res(Border.BackgroundProperty, "Surface").Res(Border.BorderBrushProperty, "Border");

    public static Border HLine() => new Border { Height = 1 }.Res(Border.BackgroundProperty, "Border");

    /// Section tabs (Params, Headers, Body…) with an optional count or dot.
    public static StackPanel Sections(IEnumerable<(string name, string? badge)> items, string selected, Action<string> pick)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        foreach (var (name, badge) in items)
        {
            var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
            content.Children.Add(new TextBlock { Text = name, VerticalAlignment = VerticalAlignment.Center });
            if (badge == "•") content.Children.Add(new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(3), VerticalAlignment = VerticalAlignment.Center }.Res(Border.BackgroundProperty, "Green"));
            else if (!string.IsNullOrEmpty(badge)) content.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8), Padding = new Thickness(5, 0), VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock { Text = badge, FontSize = 10.5, FontWeight = FontWeight.SemiBold },
            }.Res(Border.BackgroundProperty, "SurfaceAlt"));
            var b = new Button { Content = content };
            b.Classes.Add("section");
            if (name == selected) b.Classes.Add("selected");
            b.Click += (_, _) => pick(name);
            row.Children.Add(b);
        }
        return row;
    }

    /// A context menu whose items are made when it opens: a tree with hundreds of rows doesn't build thousands of menu items.
    public static ContextMenu LazyMenu(Func<object[]> items)
    {
        var menu = new ContextMenu();
        menu.Opening += (_, _) => menu.ItemsSource = items();
        return menu;
    }

    /// JSON with colours (keys, strings, numbers, literals); plain text when it isn't JSON or is too big.
    public static SelectableTextBlock Highlighted(string text, bool json)
    {
        var tb = new SelectableTextBlock { FontFamily = (FontFamily)Application.Current!.FindResource("Mono")!, FontSize = 12.5, TextWrapping = TextWrapping.Wrap };
        if (!json || text.Length > 300_000) { tb.Text = text; return tb; }
        var inlines = new InlineCollection();
        foreach (var (part, brush) in JsonTokens(text)) inlines.Add(brush == null ? new Run(part) : new Run(part) { Foreground = brush });
        tb.Inlines = inlines;
        return tb;
    }

    /// JSON text cut into coloured pieces (null brush = plain): keys, strings, numbers, true/false/null.
    public static IEnumerable<(string Text, IBrush? Brush)> JsonTokens(string text)
    {
        var key = Brush("JsonKey"); var str = Brush("JsonString"); var num = Brush("JsonNumber"); var lit = Brush("JsonLiteral");
        int i = 0, start = 0;
        while (i < text.Length)
        {
            var c = text[i];
            if (c == '"')
            {
                if (i > start) yield return (text[start..i], null);
                int j = i + 1;
                while (j < text.Length && text[j] != '"') j += text[j] == '\\' ? 2 : 1;
                j = Math.Min(j, text.Length - 1);
                int k = j + 1;
                while (k < text.Length && text[k] == ' ') k++;
                bool isKey = k < text.Length && text[k] == ':';
                yield return (text[i..(j + 1)], isKey ? key : str);
                i = j + 1; start = i; continue;
            }
            if (char.IsDigit(c) || (c == '-' && i + 1 < text.Length && char.IsDigit(text[i + 1])))
            {
                if (i > start) yield return (text[start..i], null);
                int j = i + 1;
                while (j < text.Length && (char.IsDigit(text[j]) || ".eE+-".Contains(text[j]))) j++;
                yield return (text[i..j], num);
                i = j; start = i; continue;
            }
            string? word = null;
            foreach (var w in Literals) if (string.CompareOrdinal(text, i, w, 0, w.Length) == 0) { word = w; break; }
            if (word != null)
            {
                if (i > start) yield return (text[start..i], null);
                yield return (word, lit);
                i += word.Length; start = i; continue;
            }
            i++;
        }
        if (text.Length > start) yield return (text[start..], null);
    }

    static readonly string[] Literals = { "true", "false", "null" };
}

/// Postman's trick: with text selected, typing { [ ( " or ' wraps the selection instead of replacing it,
/// and keeps it selected, so pressing { twice turns `token` into `{{token}}`. Works in every text field.
public static class BracketWrap
{
    static readonly Dictionary<string, string> Pairs = new() { ["{"] = "}", ["["] = "]", ["("] = ")", ["\""] = "\"", ["'"] = "'" };

    public static void Install() =>
        InputElement.TextInputEvent.AddClassHandler<TextBox>((tb, e) =>
        {
            if (e.Text is not { } open || !Pairs.TryGetValue(open, out var close) || tb.IsReadOnly) return;
            var (s, end) = (Math.Min(tb.SelectionStart, tb.SelectionEnd), Math.Max(tb.SelectionStart, tb.SelectionEnd));
            var text = tb.Text ?? "";
            if (end <= s || end > text.Length) return;
            tb.Text = text[..s] + open + text[s..end] + close + text[end..];
            tb.SelectionStart = s + 1;
            tb.SelectionEnd = end + 1;
            e.Handled = true;
        }, RoutingStrategies.Tunnel);
}

/// Hovering a {{variable}} in a field shows its value, read at that moment (values change often).
public static class VariableHover
{
    public static Func<string, VariableInfo>? Provider;
    /// Right-click on an undefined {{name}} → "Add variable…" (set by the window).
    public static Action<TextBox, string>? AddUndefined;
    /// Right-click on selected text → "Set as Variable…" (box, selection start, length; set by the window).
    public static Action<TextBox, int, int>? SetAsVariable;

    /// The menu a right-click opens, or null for the usual Cut / Copy / Paste one. Public for the UI check.
    public static MenuFlyout? ContextMenu(TextBox tb, Point? at)
    {
        if (Provider == null) return null;
        string? undefined = null;
        if (at is { } p && NameAt(tb, p) is { } n && Provider(n) is { Value: null, IsDynamic: false } && VariableHint.ValidName(n) != null) undefined = n;
        int start = Math.Min(tb.SelectionStart, tb.SelectionEnd), len = Math.Abs(tb.SelectionEnd - tb.SelectionStart);
        var selection = len > 0 && !tb.IsReadOnly && SetAsVariable != null;
        if (!selection && (undefined == null || AddUndefined == null)) return null;
        var m = new MenuFlyout();
        if (selection) m.Items.Add(Item("Set as Variable…", () => SetAsVariable!(tb, start, len)));
        if (undefined != null && AddUndefined != null) m.Items.Add(Item("Add variable \u201c" + undefined + "\u201d…", () => AddUndefined(tb, undefined)));
        m.Items.Add(new Separator());
        m.Items.Add(Item("Cut", tb.Cut)); m.Items.Add(Item("Copy", tb.Copy)); m.Items.Add(Item("Paste", tb.Paste));
        return m;
        static MenuItem Item(string header, Action run) { var i = new MenuItem { Header = header }; i.Click += (_, _) => run(); return i; }
    }

    public static void Attach(TextBox tb)
    {
        tb.ContextRequested += (_, e) =>
        {
            var presenter = tb.FindDescendantOfType<Avalonia.Controls.Presenters.TextPresenter>();
            Point? at = presenter != null && e.TryGetPosition(presenter, out var p) ? p : null;
            if (ContextMenu(tb, at) is not { } m) return;
            e.Handled = true;
            m.ShowAt(tb, true);
        };
        ToolTip.SetShowDelay(tb, 300);
        tb.PointerMoved += (_, e) =>
        {
            var presenter = tb.FindDescendantOfType<Avalonia.Controls.Presenters.TextPresenter>();
            var name = presenter == null ? null : NameAt(tb, e.GetPosition(presenter));
            if (name == null || Provider == null) { if (ToolTip.GetTip(tb) != null) { ToolTip.SetIsOpen(tb, false); ToolTip.SetTip(tb, null); } return; }
            var info = Provider(name);
            var text = VariableHint.Describe(info) + (info.Value == null && !info.IsDynamic && AddUndefined != null ? "\nRight-click to add it." : "");
            if (ToolTip.GetTip(tb) as string != text) ToolTip.SetTip(tb, text);
        };
        tb.PointerExited += (_, _) => { ToolTip.SetIsOpen(tb, false); ToolTip.SetTip(tb, null); };
    }

    /// The {{name}} at a point in the box's text presenter.
    public static string? NameAt(TextBox tb, Point p)
    {
        var text = tb.Text;
        if (string.IsNullOrEmpty(text) || !text.Contains("{{")) return null;
        var presenter = tb.FindDescendantOfType<Avalonia.Controls.Presenters.TextPresenter>();
        if (presenter == null) return null;
        var hit = presenter.TextLayout.HitTestPoint(p);
        if (!hit.IsInside) return null;
        var index = hit.TextPosition;
        foreach (System.Text.RegularExpressions.Match m in Vars.Token.Matches(text))
            if (index >= m.Index && index < m.Index + m.Length) return m.Groups[1].Value.Trim();
        return null;
    }
}

static class VisualExt
{
    public static T? FindDescendantOfType<T>(this Visual v) where T : Visual
    {
        foreach (var c in Avalonia.VisualTree.VisualExtensions.GetVisualChildren(v))
        {
            if (c is T t) return t;
            if (c.FindDescendantOfType<T>() is { } d) return d;
        }
        return null;
    }
}
