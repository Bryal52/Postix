using System.Diagnostics;
using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform;
using Avalonia.Threading;
using Postix.Core;

namespace Postix.UI;

/// The Visualize tab: the page made by pm.visualizer.set. On Windows it is drawn by Microsoft Edge WebView2
/// (built into Windows 10/11); without it (or on other systems) the page opens in the browser instead.
public sealed class VisualizerPane : DockPanel
{
    /// Opens a URL or file in the default browser; replaced in the UI check so nothing opens for real.
    public static Action<string> Open = url =>
    {
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); } catch (Exception e) { Log.Error("visualizer", "Could not open the browser: " + e.Message); }
    };

    /// Offline: the page may load nothing from the network and send nothing anywhere (fetch, images, frames, forms).
    /// Online: https resources only (chart libraries from CDNs, as in Postman). The policy goes first in <head>,
    /// so nothing later in the page can loosen it. The same as the Mac's.
    public static string Guarded(string html)
    {
        var csp = NetworkMode.IsOnline
            ? "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' https:; style-src 'unsafe-inline' https:; img-src data: blob: https:; font-src data: https:; connect-src https:; frame-src https:; form-action 'none'"
            : "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; connect-src 'none'; frame-src 'none'; form-action 'none'";
        var meta = $"<meta http-equiv=\"Content-Security-Policy\" content=\"{csp}\">";
        var i = html.IndexOf("<head>", StringComparison.OrdinalIgnoreCase);
        return i >= 0 ? html[..(i + 6)] + meta + html[(i + 6)..] : meta + html;
    }

    static bool? available;
    /// Whether the WebView2 runtime can be used here.
    public static bool WebViewAvailable
    {
        get
        {
            if (available is { } a) return a;
            if (!OperatingSystem.IsWindows()) return (bool)(available = false);
            try { available = !string.IsNullOrEmpty(Microsoft.Web.WebView2.Core.CoreWebView2Environment.GetAvailableBrowserVersionString()); }
            catch { available = false; }
            return available.Value;
        }
    }

    /// The fallback is showing (no WebView2): for the UI check.
    public bool Fallback { get; }
    public string? WrittenFile { get; private set; }

    public VisualizerPane(Visualization v)
    {
        if (v.Error is { } err)
        {
            var p = new StackPanel { Spacing = 8, Margin = new Thickness(16, 12) };
            p.Children.Add(Kit.Text("The visualizer template has an error", 13.5, FontWeight.SemiBold));
            p.Children.Add(new SelectableTextBlock { Text = err, Foreground = Kit.Brush("Red"), TextWrapping = TextWrapping.Wrap });
            p.Children.Add(new TextBlock { Text = "pm.visualizer.set(template, data) uses Handlebars: {{name}}, {{#each list}}…{{/each}}, {{#if x}}…{{/if}}.", FontSize = 12, TextWrapping = TextWrapping.Wrap }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
            Children.Add(new ScrollViewer { Content = p });
            return;
        }
        if (WebViewAvailable)
        {
            Children.Add(new WebView2Host(v.Html));
            return;
        }
        Fallback = true;
        var bar = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), Margin = new Thickness(16, 10, 16, 8) };
        var note = new TextBlock
        {
            Text = OperatingSystem.IsWindows()
                ? "The page needs Microsoft Edge WebView2, which isn't installed here. Open it in your browser instead."
                : "The page opens in your browser on this system.",
            FontSize = 12.5, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center,
        }.Res(TextBlock.ForegroundProperty, "TextSecondary");
        bar.Children.Add(note);
        var open = Kit.Button("Open in Browser", Icons.Export, "primary", "Save the page to a temporary file and open it", () => OpenInBrowser(v.Html));
        open.Name = "visualizeOpen";
        Grid.SetColumn(open, 1); bar.Children.Add(open);
        DockPanel.SetDock(bar, Dock.Top);
        Children.Add(bar);
        var label = Kit.Text("Page source", 12, FontWeight.SemiBold, "secondary"); label.Margin = new Thickness(16, 0, 16, 4);
        DockPanel.SetDock(label, Dock.Top);
        Children.Add(label);
        var source = new SelectableTextBlock { Text = v.Html.Length > 200_000 ? v.Html[..200_000] + "\n…" : v.Html, FontFamily = (FontFamily)Application.Current!.FindResource("Mono")!, FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(12, 8) };
        Children.Add(new Border { Child = new ScrollViewer { Content = source, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled }, Margin = new Thickness(16, 0, 16, 12), CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1) }
            .Res(Border.BackgroundProperty, "Surface").Res(Border.BorderBrushProperty, "Border"));
    }

    void OpenInBrowser(string html)
    {
        var dir = Path.Combine(Path.GetTempPath(), "Postix-Visualize");
        Directory.CreateDirectory(dir);
        foreach (var old in Directory.GetFiles(dir, "*.html").Where(f => File.GetLastWriteTimeUtc(f) < DateTime.UtcNow.AddHours(-1))) { try { File.Delete(old); } catch { } }
        var file = Path.Combine(dir, $"visualize-{DateTime.Now:HHmmss}-{Guid.NewGuid().ToString("N")[..6]}.html");
        File.WriteAllText(file, Guarded(html));
        WrittenFile = file;
        Open(new Uri(file).AbsoluteUri);
    }
}

/// Microsoft Edge WebView2 inside the Avalonia window (Windows): a child HWND with the WebView2 controller in it.
/// The page can't navigate away; links open in the default browser.
sealed class WebView2Host : NativeControlHost
{
    /// For the native check: runs a script in the page; null until the page is there.
    internal async Task<string?> Eval(string js) => controller == null ? null : await controller.CoreWebView2.ExecuteScriptAsync(js);
    internal string? StartError { get; private set; }

    readonly string html;
    /// A page too big for NavigateToString (2 MB) is loaded from a temporary file: only that file is allowed.
    string? ownFile;
    Microsoft.Web.WebView2.Core.CoreWebView2Controller? controller;
    IntPtr hwnd;

    public WebView2Host(string html) { this.html = VisualizerPane.Guarded(html); }
    /// The page's own first load; after it, the main frame may not go anywhere else.
    bool loaded;

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CreateWindowExW(int exStyle, string className, string windowName, int style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr param);
    [DllImport("user32.dll")] static extern bool DestroyWindow(IntPtr hwnd);
    const int WS_CHILD = 0x40000000, WS_VISIBLE = 0x10000000, WS_CLIPCHILDREN = 0x02000000;

    protected override IPlatformHandle CreateNativeControlCore(IPlatformHandle parent)
    {
        if (!OperatingSystem.IsWindows()) return base.CreateNativeControlCore(parent);
        hwnd = CreateWindowExW(0, "Static", "", WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN, 0, 0, 1, 1, parent.Handle, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        _ = Start();
        return new PlatformHandle(hwnd, "HWND");
    }

    async Task Start()
    {
        try
        {
            var data = Path.Combine(Path.GetTempPath(), "Postix-WebView2");
            var env = await Microsoft.Web.WebView2.Core.CoreWebView2Environment.CreateAsync(null, data);
            controller = await env.CreateCoreWebView2ControllerAsync(hwnd);
            var core = controller.CoreWebView2;
            core.Settings.AreDevToolsEnabled = false;
            core.Settings.IsStatusBarEnabled = false;
            core.Settings.AreHostObjectsAllowed = false;
            core.Settings.IsWebMessageEnabled = false;
            core.NavigationStarting += (_, e) =>
            {
                // Only our own page, once. Later navigations (also to data: pages, which would drop the policy) are
                // refused; a link the user clicked opens in the browser, a script moving the page doesn't — its URL
                // could carry the response out.
                if (!loaded) { loaded = true; return; }
                if (e.Uri == ownFile) return;
                e.Cancel = true;
                if (e.IsUserInitiated && (e.Uri.StartsWith("https://") || e.Uri.StartsWith("http://")) && NetworkMode.BlockReason(new Uri(e.Uri)) == null)
                    VisualizerPane.Open(e.Uri);
            };
            core.NewWindowRequested += (_, e) =>
            {
                e.Handled = true;
                if (e.IsUserInitiated && (e.Uri.StartsWith("https://") || e.Uri.StartsWith("http://")) && NetworkMode.BlockReason(new Uri(e.Uri)) == null)
                    VisualizerPane.Open(e.Uri);
            };
            Resize();
            if (html.Length < 1_500_000) core.NavigateToString(html);
            else
            {
                var dir = Path.Combine(Path.GetTempPath(), "Postix-Visualize");
                Directory.CreateDirectory(dir);
                var file = Path.Combine(dir, $"page-{Guid.NewGuid():N}.html");
                File.WriteAllText(file, html);
                ownFile = new Uri(file).AbsoluteUri;
                core.Navigate(ownFile);
            }
        }
        catch (Exception e) { StartError = e.ToString(); Log.Error("visualizer", "WebView2 could not start: " + e.Message); }
    }

    void Resize()
    {
        if (controller == null) return;
        var scale = TopLevel.GetTopLevel(this)?.RenderScaling ?? 1;
        controller.Bounds = new System.Drawing.Rectangle(0, 0, (int)Math.Ceiling(Bounds.Width * scale), (int)Math.Ceiling(Bounds.Height * scale));
    }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
    {
        base.OnPropertyChanged(change);
        if (change.Property == BoundsProperty) Dispatcher.UIThread.Post(Resize);
    }

    protected override void DestroyNativeControlCore(IPlatformHandle control)
    {
        try { controller?.Close(); } catch { }
        controller = null;
        if (OperatingSystem.IsWindows() && hwnd != IntPtr.Zero) { DestroyWindow(hwnd); hwnd = IntPtr.Zero; }
        else base.DestroyNativeControlCore(control);
    }
}
