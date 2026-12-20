using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;

namespace Postix.UI;

/// What "+" offers: the kinds of request a new tab can be. Ctrl+T still makes an HTTP tab at once.
public sealed class NewTabMenu : Border
{

    public NewTabMenu(AppState s, Action close)
    {
        Name = "newTabMenu";
        Padding = new Thickness(6);
        Width = 290;
        this.Res(BackgroundProperty, "Surface");
        var stack = new StackPanel { Spacing = 2 };
        stack.Children.Add(new TextBlock { Text = "NEW TAB", FontSize = 10.5, FontWeight = FontWeight.SemiBold, LetterSpacing = 0.4, Margin = new Thickness(10, 4, 0, 2) }
            .Res(TextBlock.ForegroundProperty, "TextTertiary"));
        stack.Children.Add(Row("HTTP", "Accent", "HTTP Request", "REST, GraphQL, SOAP", "Ctrl+T", true, () => { close(); s.NewTab(); }));
        if (Postix.Core.Feature.IsOn(Postix.Core.Feature.Grpc))
            stack.Children.Add(Row("gRPC", "Teal", "gRPC Request", "Protobuf, streaming", "Ctrl+Shift+G", true, () =>
            {
                close();
                s.NewGrpcTab();
            }));
        Child = stack;
    }

    static Control Row(string badge, string colorKey, string title, string detail, string shortcut, bool enabled, Action click)
    {
        var color = Kit.Brush(colorKey);
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), Margin = new Thickness(8, 7) };
        var b = new Border
        {
            Width = 46, Height = 22, CornerRadius = new CornerRadius(5), VerticalAlignment = VerticalAlignment.Center,
            Background = color is ISolidColorBrush sc ? new SolidColorBrush(sc.Color, 0.13) : Brushes.Transparent,
            Child = new TextBlock { Text = badge, FontSize = 10.5, FontWeight = FontWeight.Bold, Foreground = color, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
        };
        grid.Children.Add(b);
        var text = new StackPanel { Spacing = 1, Margin = new Thickness(10, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center };
        text.Children.Add(new TextBlock { Text = title, FontSize = 13, FontWeight = FontWeight.Medium });
        text.Children.Add(new TextBlock { Text = enabled ? detail : detail + " · not in this build yet", FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        Grid.SetColumn(text, 1);
        grid.Children.Add(text);
        var keys = new TextBlock { Text = shortcut, FontSize = 11, VerticalAlignment = VerticalAlignment.Center }.Res(TextBlock.ForegroundProperty, "TextTertiary");
        Grid.SetColumn(keys, 2);
        grid.Children.Add(keys);
        var row = new Border { CornerRadius = new CornerRadius(7), Child = grid, Cursor = new Cursor(StandardCursorType.Hand), Background = Brushes.Transparent, IsEnabled = enabled, Opacity = enabled ? 1 : 0.5 };
        row.Name = "newTab" + badge;
        row.PointerEntered += (_, _) => row.Background = Kit.Brush("Hover");
        row.PointerExited += (_, _) => row.Background = Brushes.Transparent;
        row.PointerPressed += (_, e) => { if (enabled) { e.Handled = true; click(); } };
        return row;
    }
}
