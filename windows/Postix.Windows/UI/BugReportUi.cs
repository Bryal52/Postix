using System.Diagnostics;
using Avalonia;
using Avalonia.Animation;
using Avalonia.Animation.Easings;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Styling;
using Postix.Core;

namespace Postix.UI;

/// The round bug button in the bottom-right corner. On the first launch it pulses and shows a hint
/// until the person presses "Got it" or opens the report once (the same as on the Mac).
public sealed class BugButton : Panel
{
    readonly AppState s;
    readonly Border hint;
    readonly Grid pulses = new() { Width = 30, Height = 30, IsHitTestVisible = false };
    readonly Button button;
    readonly Ellipse face = new() { Width = 30, Height = 30 };
    readonly PathIcon icon;
    public const string LadyBug = "M14,12H10V10H14M14,16H10V14H14M20,8H17.19C16.74,7.22 16.12,6.55 15.37,6.04L17,4.41L15.59,3L13.42,5.17C12.96,5.06 12.5,5 12,5C11.5,5 11.04,5.06 10.59,5.17L8.41,3L7,4.41L8.62,6.04C7.88,6.55 7.26,7.22 6.81,8H4V10H6.09C6.04,10.33 6,10.66 6,11V12H4V14H6V15C6,15.34 6.04,15.67 6.09,16H4V18H6.81C7.85,19.79 9.78,21 12,21C14.22,21 16.15,19.79 17.19,18H20V16H17.91C17.96,15.67 18,15.34 18,15V14H20V12H18V11C18,10.66 17.96,10.33 17.91,10H20V8Z";

    public bool HintVisible => hint.IsVisible;
    public Button Button => button;

    public BugButton(AppState state, Action open)
    {
        s = state;
        HorizontalAlignment = HorizontalAlignment.Right;
        VerticalAlignment = VerticalAlignment.Bottom;
        Margin = new Thickness(0, 0, 14, 12);

        var stack = new StackPanel { Spacing = 10, HorizontalAlignment = HorizontalAlignment.Right };
        hint = Hint();
        stack.Children.Add(hint);

        icon = new PathIcon { Data = Geometry.Parse(LadyBug), Width = 15, Height = 15 };
        var inner = new Grid { Width = 30, Height = 30 };
        inner.Children.Add(pulses);
        inner.Children.Add(face);
        inner.Children.Add(icon);
        button = new Button { Content = inner, Padding = new Thickness(0), Background = Brushes.Transparent, BorderThickness = new Thickness(0), CornerRadius = new CornerRadius(15), HorizontalAlignment = HorizontalAlignment.Right, Cursor = new Avalonia.Input.Cursor(Avalonia.Input.StandardCursorType.Hand) };
        button.Classes.Add("ghost");
        ToolTip.SetTip(button, "Report a bug");
        Avalonia.Automation.AutomationProperties.SetName(button, "Report a bug");
        button.Click += (_, _) => open();
        button.PointerEntered += (_, _) => Paint(true);
        button.PointerExited += (_, _) => Paint(false);
        stack.Children.Add(button);
        Children.Add(stack);
        ActualThemeVariantChanged += (_, _) => Paint(false);
        Apply();
    }

    Border Hint()
    {
        var p = new StackPanel { Spacing = 4 };
        p.Children.Add(Kit.Text("Found a bug?", 13, FontWeight.SemiBold));
        p.Children.Add(new TextBlock { Text = "Press here to report it. It takes a minute.", TextWrapping = TextWrapping.Wrap, FontSize = 12 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        var ok = Kit.Button("Got it", cls: "primary", click: MarkSeen);
        ok.HorizontalAlignment = HorizontalAlignment.Right; ok.Padding = new Thickness(10, 3); ok.FontSize = 12; ok.Margin = new Thickness(0, 4, 0, 0);
        p.Children.Add(ok);
        var card = new Border { Child = p, Padding = new Thickness(12), Width = 230, CornerRadius = new CornerRadius(10), BorderThickness = new Thickness(1), BoxShadow = BoxShadows.Parse("0 2 8 0 #22000000") }
            .Res(Border.BackgroundProperty, "Surface").Res(Border.BorderBrushProperty, "Accent");
        // A small pointer down to the button
        var arrow = new Avalonia.Controls.Shapes.Path { Data = Geometry.Parse("M0,0 L12,0 L6,7 Z"), HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, -1, 9, 0) }.Res(Shape.FillProperty, "Accent");
        var wrap = new StackPanel();
        wrap.Children.Add(card);
        wrap.Children.Add(arrow);
        return new Border { Child = wrap };
    }

    public void MarkSeen()
    {
        if (s.Settings.BugHintSeen) return;
        s.Settings.BugHintSeen = true;
        s.TabsEdited();
        Apply();
    }

    void Apply()
    {
        var first = !s.Settings.BugHintSeen;
        hint.IsVisible = first;
        pulses.Children.Clear();
        if (first)
            for (int i = 0; i < 2; i++)
            {
                var ring = new Ellipse { Width = 30, Height = 30, StrokeThickness = 2, RenderTransform = new ScaleTransform(1, 1) }.Res(Shape.StrokeProperty, "Accent");
                pulses.Children.Add(ring);
                var anim = new Animation
                {
                    Duration = TimeSpan.FromSeconds(1.6), IterationCount = IterationCount.Infinite, Delay = TimeSpan.FromSeconds(i * 0.8), Easing = new CubicEaseOut(),
                    Children =
                    {
                        new KeyFrame { Cue = new Cue(0), Setters = { new Setter(ScaleTransform.ScaleXProperty, 1.0), new Setter(ScaleTransform.ScaleYProperty, 1.0), new Setter(OpacityProperty, 0.7) } },
                        new KeyFrame { Cue = new Cue(1), Setters = { new Setter(ScaleTransform.ScaleXProperty, 1.9), new Setter(ScaleTransform.ScaleYProperty, 1.9), new Setter(OpacityProperty, 0.0) } },
                    },
                };
                ring.Opacity = i == 0 ? 0.35 : 0.2;
                _ = anim.RunAsync(ring);
            }
        Paint(false);
    }

    void Paint(bool hover)
    {
        var first = !s.Settings.BugHintSeen;
        var accent = Kit.Brush("Accent") as ISolidColorBrush;
        face.Fill = first ? new SolidColorBrush(accent?.Color ?? Colors.SlateBlue, 0.14) : Kit.Brush(hover ? "Hover" : "Surface");
        face.Stroke = first ? new SolidColorBrush(accent?.Color ?? Colors.SlateBlue, 0.5) : Kit.Brush("Border");
        face.StrokeThickness = 1;
        icon.Foreground = first || hover ? Kit.Brush("Accent") : Kit.Brush("TextSecondary");
    }
}

/// What the report holds, shown before anything leaves the PC; the issue opens in the browser for the person to submit.
public sealed class BugReportWindow : Window
{
    readonly TextBox what = new() { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 110, Watermark = "I pressed Send and…", VerticalContentAlignment = VerticalAlignment.Top };
    readonly CheckBox attachLog = new() { Content = $"Last {BugReport.LogLines} log lines (no tokens, bodies, host names or names)", IsChecked = true, FontSize = 12.5 };
    readonly CheckBox screenshot = new() { Content = "Save a screenshot of the window to Downloads, to drag into the issue", FontSize = 12.5 };
    readonly SelectableTextBlock preview = new() { FontSize = 11, TextWrapping = TextWrapping.Wrap };
    readonly string log;
    readonly Window owner;
    public string? OpenedUrl { get; private set; }
    public static bool OpenBrowser = true;

    static string Version => typeof(BugReportWindow).Assembly.GetName().Version?.ToString(3) ?? "dev";

    public BugReport.Report Report => BugReport.Build(what.Text ?? "", Version, BugReport.SystemDescription, attachLog.IsChecked == true ? log : "");

    public TextBox What => what;

    public BugReportWindow(AppState s, Window owner)
    {
        this.owner = owner;
        Title = "Report a bug";
        Width = 500; SizeToContent = SizeToContent.Height; CanResize = false;
        WindowStartupLocation = WindowStartupLocation.CenterOwner; ShowInTaskbar = false;
        log = Log.Directory is { } d ? BugReport.ReadLog(System.IO.Path.Combine(d, "postix.log")) : "";

        var p = new StackPanel { Spacing = 12, Margin = new Thickness(20) };
        var title = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        title.Children.Add(new PathIcon { Data = Geometry.Parse(BugButton.LadyBug), Width = 16, Height = 16 }.Res(PathIcon.ForegroundProperty, "Accent"));
        title.Children.Add(Kit.Text("Report a bug", 15, FontWeight.SemiBold));
        p.Children.Add(title);
        var whatBox = new StackPanel { Spacing = 5 };
        whatBox.Children.Add(Kit.Text("What happened?", 12, cls: "secondary"));
        whatBox.Children.Add(what);
        p.Children.Add(whatBox);
        var attached = new StackPanel { Spacing = 6 };
        attached.Children.Add(Kit.Text("Attached", 12, cls: "secondary"));
        var sys = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        sys.Children.Add(new PathIcon { Data = Geometry.Parse(Icons.Check), Width = 12, Height = 12 }.Res(PathIcon.ForegroundProperty, "Green"));
        sys.Children.Add(Kit.Text($"Postix {Version} · {BugReport.SystemDescription}", 12.5));
        attached.Children.Add(sys);
        attached.Children.Add(attachLog);
        attached.Children.Add(screenshot);
        p.Children.Add(attached);
        var exp = new Expander
        {
            Header = "Show what will be sent", HorizontalAlignment = HorizontalAlignment.Stretch,
            Content = new ScrollViewer { Content = preview, Height = 160 },
        };
        exp.Expanding += (_, _) => UpdatePreview();
        what.TextChanged += (_, _) => UpdatePreview();
        attachLog.IsCheckedChanged += (_, _) => UpdatePreview();
        preview.FontFamily = (FontFamily)Application.Current!.FindResource("Mono")!;
        p.Children.Add(exp);
        p.Children.Add(new TextBlock { Text = "The issue on GitHub is public. It opens in your browser so you can read it and press Submit yourself.", TextWrapping = TextWrapping.Wrap, FontSize = 11.5 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
        var cancel = Kit.Button("Cancel", click: Close); cancel.IsCancel = true;
        var go = Kit.Button("Open on GitHub", Icons.Export, "primary", null, Send);
        buttons.Children.Add(cancel); buttons.Children.Add(go);
        p.Children.Add(buttons);
        Content = p;
        Opened += (_, _) => what.Focus();
        UpdatePreview();
    }

    void UpdatePreview() => preview.Text = Report.Body;

    public void Send()
    {
        var r = Report;
        if (screenshot.IsChecked == true) SaveScreenshot();
        OpenedUrl = BugReport.IssueUrl(r);
        Log.Info("app", $"Bug report opened on GitHub ({r.Body.Length} characters, log: {(attachLog.IsChecked == true ? "yes" : "no")})");
        if (OpenBrowser)
            try { Process.Start(new ProcessStartInfo(OpenedUrl) { UseShellExecute = true }); } catch (Exception e) { Log.Error("app", "Could not open the browser: " + e.Message); }
        Close();
    }

    void SaveScreenshot()
    {
        try
        {
            var size = new PixelSize((int)owner.Bounds.Width, (int)owner.Bounds.Height);
            using var bmp = new RenderTargetBitmap(size);
            bmp.Render(owner);
            var dir = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
            Directory.CreateDirectory(dir);
            var file = System.IO.Path.Combine(dir, $"Postix screenshot {DateTime.Now:yyyy-MM-dd HH.mm.ss}.png");
            if (File.Exists(file)) return;
            bmp.Save(file);
            if (OperatingSystem.IsWindows() && OpenBrowser) Process.Start("explorer.exe", $"/select,\"{file}\"");
        }
        catch (Exception e) { Log.Error("app", "Could not save the screenshot: " + e.Message); }
    }
}
