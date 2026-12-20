using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Postix.Core;

namespace Postix.UI;

/// "Generate Code": the request as code for another language.
public sealed class CodeWindow : Window
{
    static SnippetLanguage last = SnippetLanguage.javaOkHttp;
    static bool fill = true;

    public ListBox Languages { get; } = new();
    public TextBox Output { get; } = new();
    public CheckBox Fill { get; } = new() { Content = "Fill in variables" };
    readonly AppState s; readonly Tab t;

    public static async Task Show(Window owner, AppState s, Tab t) => await new CodeWindow(s, t).ShowDialog(owner);

    public CodeWindow(AppState s, Tab t)
    {
        this.s = s; this.t = t;
        Title = "Generate Code";
        Width = 860; Height = 560; MinWidth = 600; MinHeight = 360;
        WindowStartupLocation = WindowStartupLocation.CenterOwner; ShowInTaskbar = false;

        var langs = Enum.GetValues<SnippetLanguage>();
        Languages.ItemsSource = langs.Select(CodeRequest.Title).ToList();
        Languages.SelectedIndex = Array.IndexOf(langs, last);
        Languages.Width = 200;
        Languages.SelectionChanged += (_, _) => { if (Languages.SelectedIndex >= 0) { last = langs[Languages.SelectedIndex]; Render(); } };
        var left = new Border { BorderThickness = new Thickness(0, 0, 1, 0), Padding = new Thickness(6), Child = Languages };
        left.Res(Border.BorderBrushProperty, "Border").Res(Border.BackgroundProperty, "Sidebar");

        Output.IsReadOnly = true; Output.AcceptsReturn = true; Output.TextWrapping = TextWrapping.NoWrap;
        Output.Classes.Add("code");
        ScrollViewer.SetHorizontalScrollBarVisibility(Output, Avalonia.Controls.Primitives.ScrollBarVisibility.Auto);
        Fill.IsChecked = fill;
        Fill.IsCheckedChanged += (_, _) => { fill = Fill.IsChecked == true; Render(); };

        var top = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto"), ColumnSpacing = 8, Margin = new Thickness(0, 0, 0, 8) };
        top.Children.Add(new TextBlock { Text = "Copy it into your project. Add the library it uses if you don't have it yet.", FontSize = 12, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap }
            .Res(TextBlock.ForegroundProperty, "TextSecondary"));
        Grid.SetColumn(Fill, 1); top.Children.Add(Fill);
        var copy = Kit.Button("Copy", Icons.Copy, "primary", "Copy the code", () => { _ = Clipboard?.SetTextAsync(Output.Text ?? ""); Title = "Generate Code · copied"; });
        Grid.SetColumn(copy, 2); top.Children.Add(copy);

        var right = new DockPanel { Margin = new Thickness(14) };
        DockPanel.SetDock(top, Dock.Top);
        right.Children.Add(top);
        right.Children.Add(Output);

        var root = new DockPanel();
        DockPanel.SetDock(left, Dock.Left);
        root.Children.Add(left);
        root.Children.Add(right);
        Content = root;
        Render();
    }

    public void Render()
    {
        var store = s.StoreFor(t);
        Func<string, string>? filler = fill ? (x => store.ReplaceIn(x, new Dictionary<string, string>())) : null;
        string? token = null;
        if (t.Spec.Auth.Type == AuthType.oauth2 && fill) token = s.OAuthToken(t)?.AccessToken;
        Output.Text = CodeGen.Code(new CodeRequest(t.Spec, filler, token), last);
    }
}
