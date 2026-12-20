using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Postix.Core;

namespace Postix.UI;

/// Settings: Features (the security features, each off until switched on here) and Certificates & Proxy.
public sealed class FeaturesWindow : Window
{
    public List<ToggleSwitch> Switches { get; } = new();
    /// The function switches by feature id (Switches has the three security ones first).
    public Dictionary<string, ToggleSwitch> FlagSwitches { get; } = new();
    public string Section { get; private set; } = "Features";
    public NetworkView Network { get; }
    readonly ContentControl body = new();
    readonly ContentControl sections = new();
    readonly StackPanel features;
    Border? featuresHost, networkHost;

    public FeaturesWindow(AppState s, MainWindow main, string section = "Features", NetworkConfig? network = null)
    {
        Title = "Postix Settings";
        Width = 600; Height = 660; CanResize = false;
        WindowStartupLocation = WindowStartupLocation.CenterOwner; ShowInTaskbar = false;
        var panel = new StackPanel { Spacing = 0 };
        features = panel;
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 0, 0, 4) };
        head.Children.Add(Kit.Text("Features", 15, FontWeight.SemiBold));
        var beta = new Border { CornerRadius = new CornerRadius(8), Padding = new Thickness(6, 1), VerticalAlignment = VerticalAlignment.Center,
            Child = new TextBlock { Text = "BETA", FontSize = 9.5, FontWeight = FontWeight.Bold }.Res(TextBlock.ForegroundProperty, "Accent") };
        beta.Res(Border.BackgroundProperty, "Selected");
        head.Children.Add(beta);
        panel.Children.Add(head);
        panel.Children.Add(new TextBlock { Text = "Turn on the parts you want, turn off what you don't use. Nothing is ever lost: switching back brings it all back.", FontSize = 12, Margin = new Thickness(0, 0, 0, 14), TextWrapping = TextWrapping.Wrap }
            .Res(TextBlock.ForegroundProperty, "TextSecondary"));
        panel.Children.Add(GroupTitle("Security"));

        var card = new Border { CornerRadius = new CornerRadius(10), BorderThickness = new Thickness(1) };
        card.Res(Border.BackgroundProperty, "Surface");
        card.Res(Border.BorderBrushProperty, "Border");
        var rows = new StackPanel();
        rows.Children.Add(Row("Encrypt data files", Icons.Lock,
            "Collections, environments, globals and open tabs are written encrypted for your Windows account (DPAPI). Off: they're written as plain JSON again.",
            s.Settings.EncryptFiles, on => s.SetEncryptFiles(on)));
        rows.Children.Add(Kit.HLine());
        rows.Children.Add(Row("Export with a password", Icons.Export,
            "Adds \"Export with Password…\" to collections and environments: a .postix file nobody can open without the password. Opening such files always works.",
            s.Settings.PasswordExport, on => { s.Settings.PasswordExport = on; s.TabsEdited(); main.RefreshFeatures(); }));
        rows.Children.Add(Kit.HLine());
        rows.Children.Add(Row("Lock with " + WindowsHello.Name, Icons.Lock,
            "Adds a lock button to the left bar: the window stays empty until Windows Hello (face, fingerprint or PIN), at start, after sleep and when Windows locks.",
            s.Settings.AppLockFeature, on => { s.Settings.AppLockFeature = on; if (!on) s.Settings.AppLock = false; s.TabsEdited(); main.RefreshFeatures(); }));
        card.Child = rows;
        panel.Children.Add(card);
        // Every other function: on until switched off
        foreach (var g in Feature.Groups)
        {
            panel.Children.Add(GroupTitle(g));
            var gc = new Border { CornerRadius = new CornerRadius(10), BorderThickness = new Thickness(1) };
            gc.Res(Border.BackgroundProperty, "Surface");
            gc.Res(Border.BorderBrushProperty, "Border");
            var list = new StackPanel();
            foreach (var f in Feature.All.Where(x => x.Group == g))
            {
                if (list.Children.Count > 0) list.Children.Add(Kit.HLine());
                var id = f.Id;
                var row = Row(f.Title, FeatureUi.Icon(id), f.Detail, Feature.IsOn(id), on =>
                {
                    Feature.Set(id, on);
                    if (id == Feature.CertificatesProxy) ShowSection(Section);
                });
                row.Margin = new Thickness(12, 8);
                FlagSwitches[id] = Switches[^1];
                list.Children.Add(row);
            }
            gc.Child = list;
            panel.Children.Add(gc);
        }
        Network = new NetworkView(network ?? NetworkConfig.Shared ?? new NetworkConfig(null, new MemoryVault()));

        var root = new DockPanel();
        var top = new Border { Child = sections, Padding = new Thickness(16, 10, 16, 8), BorderThickness = new Thickness(0, 0, 0, 1) }.Res(Border.BorderBrushProperty, "Border");
        DockPanel.SetDock(top, Dock.Top);
        root.Children.Add(top);
        var close = Kit.Button("Done", cls: "primary", click: Close);
        close.IsDefault = true; close.IsCancel = true;
        close.HorizontalAlignment = HorizontalAlignment.Right;
        close.Margin = new Thickness(20, 10, 20, 14);
        DockPanel.SetDock(close, Dock.Bottom);
        root.Children.Add(close);
        root.Children.Add(new ScrollViewer { Content = body, HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled });
        Content = root;
        ShowSection(section);
    }

    public void ShowSection(string name)
    {
        Section = name;
        // Certificates & Proxy switched off in Features: its section is hidden
        if (!Feature.IsOn(Feature.CertificatesProxy) && name != "Features") name = Section = "Features";
        var names = Feature.IsOn(Feature.CertificatesProxy) ? new[] { ("Features", (string?)null), ("Certificates & Proxy", null) } : new[] { ("Features", (string?)null) };
        sections.Content = Kit.Sections(names, name, ShowSection);
        featuresHost ??= new Border { Child = features, Padding = new Thickness(20) };
        networkHost ??= new Border { Child = Network, Padding = new Thickness(20) };
        body.Content = name == "Features" ? featuresHost : networkHost;
    }

    static Control GroupTitle(string t) =>
        new TextBlock { Text = t.ToUpperInvariant(), FontSize = 10.5, FontWeight = FontWeight.SemiBold, LetterSpacing = 0.4, Margin = new Thickness(4, 14, 0, 6) }
            .Res(TextBlock.ForegroundProperty, "TextTertiary");

    Control Row(string title, string icon, string detail, bool on, Action<bool> changed)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), Margin = new Thickness(12) };
        var ic = Kit.Icon(icon, 16);
        ic.VerticalAlignment = VerticalAlignment.Top; ic.Margin = new Thickness(0, 2, 12, 0);
        ic.Res(PathIcon.ForegroundProperty, "Accent");
        g.Children.Add(ic);
        var text = new StackPanel { Spacing = 3 };
        text.Children.Add(Kit.Text(title, 13, FontWeight.Medium));
        text.Children.Add(new TextBlock { Text = detail, FontSize = 11.5, TextWrapping = TextWrapping.Wrap }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        Grid.SetColumn(text, 1);
        g.Children.Add(text);
        var sw = new ToggleSwitch { IsChecked = on, OnContent = null, OffContent = null, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(12, -4, 0, 0) };
        sw.IsCheckedChanged += (_, _) => changed(sw.IsChecked == true);
        Switches.Add(sw);
        Grid.SetColumn(sw, 2);
        g.Children.Add(sw);
        return g;
    }
}
