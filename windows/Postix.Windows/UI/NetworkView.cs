using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Postix.Core;

namespace Postix.UI;

/// Settings → Certificates & Proxy: client certificates (mTLS) per host and the proxy every request uses.
/// Hosts, file paths and the proxy address go to network.json; passwords are encrypted for your Windows account.
public sealed class NetworkView : StackPanel
{
    readonly NetworkConfig config;
    NetworkSettings settings;
    readonly StackPanel certRows = new();
    readonly ContentControl proxyHost = new();
    /// Picks a .pfx/.p12 file; replaced in the UI check (no file dialog there).
    public static Func<Visual, Task<string?>> PickFile = async v =>
    {
        if (TopLevel.GetTopLevel(v) is not { } top) return null;
        var files = await top.StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = "Choose a client certificate (.pfx or .p12)", AllowMultiple = false,
            FileTypeFilter = new[] { new FilePickerFileType("Certificates") { Patterns = new[] { "*.pfx", "*.p12" } }, FilePickerFileTypes.All },
        });
        return files.FirstOrDefault()?.TryGetLocalPath();
    };

    public List<TextBox> HostBoxes { get; } = new();
    public List<TextBlock> StatusLines { get; } = new();
    public string ProxyMode => settings.Proxy.Mode.ToString();

    public NetworkView(NetworkConfig config)
    {
        this.config = config;
        settings = config.Settings;
        Spacing = 0;
        Children.Add(Kit.Text("Certificates & Proxy", 15, FontWeight.SemiBold));
        Children.Add(Note("Used by every request: Send, Runner, OAuth tokens and pm.sendRequest. Passwords are stored encrypted for your Windows account.", 12, new Thickness(0, 4, 0, 16)));

        Children.Add(SectionTitle("Client certificates", Icons.Certificate));
        Children.Add(Note("For servers that want mutual TLS (mTLS). Postix sends the certificate only to its host; wildcards like *.bank.test work.", 11.5, new Thickness(0, 0, 0, 8)));
        Children.Add(Kit.Card(certRows));
        var add = Kit.Button("Add Certificate", Icons.Plus, null, "Add a client certificate for a host", () => { settings.Certificates.Add(new ClientCertificate()); Commit(); RenderCerts(); });
        add.Name = "addCertificate";
        add.Margin = new Thickness(0, 8, 0, 0);
        add.HorizontalAlignment = HorizontalAlignment.Left;
        Children.Add(add);

        var proxyTitle = SectionTitle("Proxy", Icons.Web); proxyTitle.Margin = new Thickness(0, 22, 0, 4);
        Children.Add(proxyTitle);
        Children.Add(proxyHost);
        RenderCerts();
        RenderProxy();
    }

    void Commit() => config.Settings = settings;

    static TextBlock Note(string text, double size, Thickness margin) =>
        new TextBlock { Text = text, FontSize = size, TextWrapping = TextWrapping.Wrap, Margin = margin }.Res(TextBlock.ForegroundProperty, "TextSecondary");

    static Control SectionTitle(string title, string icon)
    {
        var p = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7, Margin = new Thickness(0, 0, 0, 4) };
        var ic = Kit.Icon(icon, 14); ic.Res(PathIcon.ForegroundProperty, "Accent");
        p.Children.Add(ic);
        p.Children.Add(Kit.Text(title, 13, FontWeight.SemiBold));
        return p;
    }

    static TextBlock Label(string text) => new TextBlock { Text = text, FontSize = 11, FontWeight = FontWeight.Medium, Margin = new Thickness(0, 0, 0, 4) }.Res(TextBlock.ForegroundProperty, "TextSecondary");

    // MARK: Certificates

    void RenderCerts()
    {
        certRows.Children.Clear(); HostBoxes.Clear(); StatusLines.Clear();
        if (settings.Certificates.Count == 0)
            certRows.Children.Add(new TextBlock { Text = "No certificates yet.", FontSize = 12, Margin = new Thickness(12) }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
        for (int i = 0; i < settings.Certificates.Count; i++)
        {
            if (i > 0) certRows.Children.Add(Kit.HLine());
            certRows.Children.Add(CertRow(settings.Certificates[i]));
        }
    }

    Control CertRow(ClientCertificate cert)
    {
        var p = new StackPanel { Spacing = 8, Margin = new Thickness(12), Opacity = cert.Enabled ? 1 : 0.6 };
        var top = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), ColumnSpacing = 8 };
        var on = new ToggleSwitch { IsChecked = cert.Enabled, OnContent = null, OffContent = null, VerticalAlignment = VerticalAlignment.Center };
        ToolTip.SetTip(on, cert.Enabled ? "Used for this host" : "Not used");
        on.IsCheckedChanged += (_, _) => { cert.Enabled = on.IsChecked == true; p.Opacity = cert.Enabled ? 1 : 0.6; Commit(); };
        top.Children.Add(on);
        var host = new TextBox { Text = cert.Host, Watermark = "api.bank.test or *.bank.test:8443" };
        host.TextChanged += (_, _) => { cert.Host = host.Text ?? ""; Commit(); };
        HostBoxes.Add(host);
        Grid.SetColumn(host, 1); top.Children.Add(host);
        var del = Kit.Button(null, Icons.Trash, "ghost", "Remove this certificate and its password", () => { config.RemoveCertificate(cert.Id); settings = config.Settings; RenderCerts(); });
        Grid.SetColumn(del, 2); top.Children.Add(del);
        p.Children.Add(top);

        var status = new TextBlock { FontSize = 11.5, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center };
        StatusLines.Add(status);
        void Status()
        {
            if (cert.Path.Length == 0) { status.Text = ""; return; }
            var (ok, text) = StatusOf(cert, config.Passphrase(cert.Id));
            status.Text = (ok ? "✓ " : "⚠ ") + text;
            status.Foreground = Kit.Brush(ok ? "Green" : "Red");
        }

        var file = new Grid { ColumnDefinitions = new ColumnDefinitions("30,*,Auto"), ColumnSpacing = 8 };
        var fi = Kit.Icon(Icons.File, 14); fi.Res(PathIcon.ForegroundProperty, "TextSecondary"); fi.HorizontalAlignment = HorizontalAlignment.Center;
        file.Children.Add(fi);
        var path = new TextBlock { Text = cert.Path.Length == 0 ? "No file chosen" : cert.Path, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
        path.Res(TextBlock.ForegroundProperty, cert.Path.Length == 0 ? "TextTertiary" : "Text");
        ToolTip.SetTip(path, cert.Path);
        Grid.SetColumn(path, 1); file.Children.Add(path);
        var choose = Kit.Button("Choose…", null, null, "Choose a .pfx or .p12 file", async () =>
        {
            if (await PickFile(this) is { } chosen) { cert.Path = chosen; Commit(); path.Text = chosen; path.Res(TextBlock.ForegroundProperty, "Text"); ToolTip.SetTip(path, chosen); Status(); }
        });
        Grid.SetColumn(choose, 2); file.Children.Add(choose);
        p.Children.Add(file);

        var pw = new Grid { ColumnDefinitions = new ColumnDefinitions("30,200,*"), ColumnSpacing = 8 };
        var box = new TextBox { Text = config.Passphrase(cert.Id), PasswordChar = '•', Watermark = "File password" };
        box.TextChanged += (_, _) => { config.SetPassphrase(box.Text ?? "", cert.Id); Status(); };
        Grid.SetColumn(box, 1); pw.Children.Add(box);
        Grid.SetColumn(status, 2); pw.Children.Add(status);
        p.Children.Add(pw);
        Status();
        return p;
    }

    /// "Ready: postix-client" or what's wrong, for the row's status line.
    public static (bool ok, string text) StatusOf(ClientCertificate cert, string passphrase)
    {
        var host = cert.Pattern().host is { Length: > 0 } h ? h : "this host";
        try
        {
            using var c = NetworkConfig.Load(Environment.ExpandEnvironmentVariables(cert.Path), passphrase, host);
            return (true, "Ready: " + (c.GetNameInfo(System.Security.Cryptography.X509Certificates.X509NameType.SimpleName, false) is { Length: > 0 } n ? n : "certificate"));
        }
        catch (Exception e)
        {
            return (false, e.Message.Replace(" Fix it in Settings → Certificates & Proxy.", "").Replace(" Check the path in Settings → Certificates & Proxy.", ""));
        }
    }

    // MARK: Proxy

    public void SetProxyMode(Core.ProxyMode m) { settings.Proxy.Mode = m; Commit(); RenderProxy(); }

    void RenderProxy()
    {
        var p = new StackPanel();
        var modes = Enum.GetValues<Core.ProxyMode>();
        var picker = Kit.Sections(modes.Select(m => (ProxySettings.Title(m), (string?)null)), ProxySettings.Title(settings.Proxy.Mode),
            title => SetProxyMode(modes.First(m => ProxySettings.Title(m) == title)));
        picker.Margin = new Thickness(0, 0, 0, 8);
        p.Children.Add(picker);
        p.Children.Add(Note(settings.Proxy.Mode switch
        {
            Core.ProxyMode.system => "Uses the proxy from Windows Settings → Network & internet → Proxy, if one is set.",
            Core.ProxyMode.none => "Connects straight to every server, even if Windows has a proxy set.",
            _ => "Every request goes through this proxy, except the hosts listed below.",
        }, 11.5, new Thickness(0, 0, 0, settings.Proxy.Mode == Core.ProxyMode.custom ? 10 : 0)));
        if (settings.Proxy.Mode == Core.ProxyMode.custom)
        {
            var px = settings.Proxy;
            var form = new StackPanel { Spacing = 10, Margin = new Thickness(12) };
            var row1 = new Grid { ColumnDefinitions = new ColumnDefinitions("*,90"), ColumnSpacing = 8 };
            row1.Children.Add(Field("Host", "proxy.corp.test", px.Host, v => px.Host = v, "proxyHost"));
            var port = Field("Port", "8080", px.Port.ToString(), v => { if (int.TryParse(v, out var n)) px.Port = n; }, "proxyPort");
            Grid.SetColumn(port, 1); row1.Children.Add(port);
            form.Children.Add(row1);
            var kinds = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16 };
            foreach (var (label, get, set) in new (string, Func<bool>, Action<bool>)[] { ("HTTP", () => px.ForHttp, v => px.ForHttp = v), ("HTTPS", () => px.ForHttps, v => px.ForHttps = v) })
            {
                var cb = new CheckBox { Content = label, IsChecked = get(), FontSize = 12 };
                cb.IsCheckedChanged += (_, _) => { set(cb.IsChecked == true); Commit(); };
                kinds.Children.Add(cb);
            }
            form.Children.Add(kinds);
            var row2 = new Grid { ColumnDefinitions = new ColumnDefinitions("*,*"), ColumnSpacing = 8 };
            row2.Children.Add(Field("Username", "optional", px.Username, v => px.Username = v, "proxyUser"));
            var pwPanel = new StackPanel();
            pwPanel.Children.Add(Label("Password"));
            var pw = new TextBox { Text = px.Username.Length > 0 ? config.ProxyPassword : "", PasswordChar = '•', Watermark = "optional", Name = "proxyPassword" };
            pw.TextChanged += (_, _) => config.ProxyPassword = pw.Text ?? "";
            pwPanel.Children.Add(pw);
            Grid.SetColumn(pwPanel, 1); row2.Children.Add(pwPanel);
            form.Children.Add(row2);
            form.Children.Add(Field("Don't use the proxy for", "intranet.test, *.corp.test", px.Bypass, v => px.Bypass = v, "proxyBypass"));
            form.Children.Add(new TextBlock { Text = "localhost and 127.0.0.1 always skip the proxy.", FontSize = 11 }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
            p.Children.Add(Kit.Card(form));
        }
        proxyHost.Content = p;
    }

    Control Field(string title, string hint, string value, Action<string> set, string name)
    {
        var p = new StackPanel();
        p.Children.Add(Label(title));
        var tb = new TextBox { Text = value, Watermark = hint, Name = name };
        tb.TextChanged += (_, _) => { set(tb.Text ?? ""); Commit(); };
        p.Children.Add(tb);
        return p;
    }
}
