using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Postix.Core;

namespace Postix.UI;

static class NetIcons
{
    public const string WifiOff = "M2.28,3L1,4.27L2.47,5.74C2.04,6 1.61,6.29 1.2,6.6L3,9C3.53,8.6 4.08,8.25 4.66,7.93L6.89,10.16C6.15,10.5 5.44,10.91 4.8,11.4L6.6,13.8C7.38,13.22 8.26,12.77 9.2,12.47L11.75,15C10.5,15.07 9.34,15.5 8.4,16.2L12,21L14.46,17.73L17.74,21L19,19.72M12,3C9.85,3 7.8,3.38 5.9,4.07L8.29,6.47C9.5,6.16 10.72,6 12,6C15.38,6 18.5,7.11 21,9L22.8,6.6C19.79,4.34 16.06,3 12,3M12,9C11.62,9 11.25,9 10.88,9.05L14.07,12.25C15.29,12.53 16.43,13.07 17.4,13.8L19.2,11.4C17.2,9.89 14.7,9 12,9Z";
    public const string Refresh = "M17.65,6.35C16.2,4.9 14.21,4 12,4A8,8 0 0,0 4,12A8,8 0 0,0 12,20C15.73,20 18.84,17.45 19.73,14H17.65C16.83,16.33 14.61,18 12,18A6,6 0 0,1 6,12A6,6 0 0,1 12,6C13.66,6 15.14,6.69 16.22,7.78L13,11H20V4L17.65,6.35Z";
}

/// Online / Offline for the whole app. Offline until the user picks Online; the choice is kept in the
/// always-encrypted settings file (AppSettingsStore).
public sealed class NetworkModeController
{
    public enum CheckState { None, Checking, Available, Unavailable }

    /// The real app sets one with the settings file (App.axaml.cs); checks use one without, so nothing is written.
    public static NetworkModeController Shared { get; set; } = new(null);

    public bool Online { get; private set; }
    public CheckState Check { get; private set; }
    /// The pulse and "Switch to Online here" bubble after something was held back by Offline.
    public bool HintShown { get; private set; }
    public AppSettingsStore? Store { get; }
    public event Action? Changed;
    DispatcherTimer? hintTimer;

    static NetworkModeController()
    {
        NetworkMode.OnBlocked += () => Dispatcher.UIThread.Post(() => Shared.ShowHint());
    }

    public NetworkModeController(AppSettingsStore? store)
    {
        Store = store;
        if (store != null)
        {
            var saved = store.Load();
            Online = saved.Online;
            NetworkMode.IsOnline = saved.Online;
            if (store.Problem is { } p) Log.Info("network", p);
            Log.Info("network", "Started " + (saved.Online ? "Online" : "Offline"));
        }
        else Online = NetworkMode.IsOnline;   // no settings file (checks): show the mode as it is
    }

    public void SetOnline(bool on)
    {
        NetworkMode.IsOnline = on;
        Online = on;
        Store?.Save(new AppSettingsStore.Settings { Online = on });
        Log.Info("network", on ? "Switched to Online" : "Switched to Offline");
        if (on) { HideHint(); RunCheck(); }
        Changed?.Invoke();
    }

    public void RunCheck()
    {
        if (Check == CheckState.Checking) return;
        Check = CheckState.Checking;
        Changed?.Invoke();
        _ = Task.Run(async () =>
        {
            var ok = await NetworkMode.CheckNetwork();
            Dispatcher.UIThread.Post(() => { Check = ok ? CheckState.Available : CheckState.Unavailable; Changed?.Invoke(); });
        });
    }

    public void ShowHint()
    {
        if (Online) return;
        HintShown = true;
        hintTimer?.Stop();
        hintTimer = DispatcherTimer.RunOnce(HideHint, TimeSpan.FromSeconds(8)) as DispatcherTimer;
        Changed?.Invoke();
    }

    public void HideHint()
    {
        hintTimer?.Stop();
        if (!HintShown) return;
        HintShown = false;
        Changed?.Invoke();
    }
}

/// The pill next to the environment picker: a dot and "Online"/"Offline"; a click opens the three choices.
public sealed class NetworkModePill : Grid
{
    readonly NetworkModeController mode;
    readonly Border pill = new() { CornerRadius = new CornerRadius(10), Height = 22, Padding = new Thickness(9, 0), Cursor = new Cursor(StandardCursorType.Hand), BorderThickness = new Thickness(1) };
    readonly Border ring = new() { CornerRadius = new CornerRadius(12), BorderThickness = new Thickness(2), IsHitTestVisible = false, Margin = new Thickness(-3), Opacity = 0 };
    readonly Ellipse dot = new() { Width = 7, Height = 7, VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock label = new() { FontSize = 11.5, FontWeight = FontWeight.SemiBold, VerticalAlignment = VerticalAlignment.Center };
    readonly Flyout flyout;
    DispatcherTimer? pulse;
    public NetworkModePopover Popover { get; }

    public NetworkModePill(NetworkModeController mode)
    {
        this.mode = mode;
        Name = "networkModePill";
        VerticalAlignment = VerticalAlignment.Center;
        Margin = new Thickness(6, 0, 2, 0);
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
        row.Children.Add(dot);
        row.Children.Add(label);
        row.Children.Add(Kit.Icon(Icons.ChevronDown, 10).Res(PathIcon.ForegroundProperty, "TextTertiary"));
        pill.Child = row;
        pill.Res(Border.BackgroundProperty, "Surface");
        ring.Res(Border.BorderBrushProperty, "Accent");
        Children.Add(ring);
        Children.Add(pill);
        Popover = new NetworkModePopover(mode);
        flyout = new Flyout { Content = Popover, Placement = PlacementMode.BottomEdgeAlignedRight };
        pill.PointerPressed += (_, _) => { mode.HideHint(); flyout.ShowAt(pill); };
        mode.Changed += Update;
        Update();
    }

    void Update()
    {
        dot.Fill = Kit.Brush(mode.Online ? "Green" : "Amber");
        label.Text = mode.Online ? "Online" : "Offline";
        pill.BorderBrush = mode.HintShown ? Kit.Brush("Accent") : Kit.Brush("Border");
        ToolTip.SetTip(pill, mode.Online ? "Online: requests go anywhere. Click to change."
            : "Offline: only this PC and the local network are reached. Click to change.");
        if (mode.HintShown && pulse == null)
        {
            var phase = 0.0;
            pulse = new DispatcherTimer(TimeSpan.FromMilliseconds(40), DispatcherPriority.Background, (_, _) =>
            {
                phase = (phase + 0.04) % 1;
                ring.Opacity = 0.7 * (1 - phase);
                ring.Margin = new Thickness(-3 - 8 * phase);
            });
            pulse.Start();
        }
        else if (!mode.HintShown && pulse != null) { pulse.Stop(); pulse = null; ring.Opacity = 0; }
        Popover.Update();
    }
}

/// Online, Offline, Check network — and what the check found.
public sealed class NetworkModePopover : Border
{
    readonly NetworkModeController mode;
    readonly StackPanel stack = new() { Spacing = 10, Width = 320 };

    public NetworkModePopover(NetworkModeController mode)
    {
        this.mode = mode;
        Name = "networkModePopover";
        Padding = new Thickness(14);
        this.Res(BackgroundProperty, "Surface");
        Child = stack;
        Update();
    }

    public void Update()
    {
        stack.Children.Clear();
        stack.Children.Add(Kit.Text("Network", 13, FontWeight.SemiBold));
        var choices = new UniformGrid { Columns = 3, ColumnSpacing = 6 };
        choices.Children.Add(Choice("Online", Icons.Web, mode.Online, () => mode.SetOnline(true)));
        choices.Children.Add(Choice("Offline", NetIcons.WifiOff, !mode.Online, () => mode.SetOnline(false)));
        choices.Children.Add(Choice("Check network", NetIcons.Refresh, false, mode.RunCheck));
        stack.Children.Add(choices);
        stack.Children.Add(new TextBlock
        {
            Text = mode.Online ? "Requests go to any server." : "Only this PC and the local network (localhost, 192.168.x.x, …) are reached.",
            FontSize = 11.5, TextWrapping = TextWrapping.Wrap,
        }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        switch (mode.Check)
        {
            case NetworkModeController.CheckState.Checking:
                stack.Children.Add(new TextBlock { Text = "Checking the network…", FontSize = 11.5 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
                break;
            case NetworkModeController.CheckState.Available or NetworkModeController.CheckState.Unavailable:
                var ok = mode.Check == NetworkModeController.CheckState.Available;
                var color = Kit.Brush(ok ? "Green" : "Amber");
                var status = new Border
                {
                    Name = "networkStatus",
                    CornerRadius = new CornerRadius(7), Padding = new Thickness(8),
                    Background = color is ISolidColorBrush b ? new SolidColorBrush(b.Color, 0.1) : Brushes.Transparent,
                    Cursor = new Cursor(StandardCursorType.Hand),
                    Child = new TextBlock
                    {
                        Text = ok ? "Network is available — you can work online and offline." : "No network — you can only work offline.",
                        FontSize = 11.5, FontWeight = FontWeight.Medium, Foreground = color, TextWrapping = TextWrapping.Wrap,
                    },
                };
                ToolTip.SetTip(status, "Click to check again");
                status.PointerPressed += (_, _) => mode.RunCheck();
                stack.Children.Add(status);
                break;
        }
    }

    static Control Choice(string title, string icon, bool selected, Action click)
    {
        var b = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Center,
            Padding = new Thickness(4, 8), CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1),
            Content = new StackPanel
            {
                Spacing = 4, HorizontalAlignment = HorizontalAlignment.Center,
                Children = { Kit.Icon(icon, 15), new TextBlock { Text = title, FontSize = 11, FontWeight = FontWeight.Medium, HorizontalAlignment = HorizontalAlignment.Center } },
            },
        };
        b.Name = "networkChoice" + title.Replace(" ", "");
        if (selected)
        {
            var accent = Kit.Brush("Accent");
            b.Foreground = accent;
            b.BorderBrush = accent;
            b.Background = accent is ISolidColorBrush a ? new SolidColorBrush(a.Color, 0.12) : Brushes.Transparent;
        }
        else { b.Res(BackgroundProperty, "SurfaceAlt"); b.Res(BorderBrushProperty, "Border"); }
        b.Click += (_, _) => click();
        return b;
    }
}

/// The bubble under the pill: "Switch to Online here".
public sealed class NetworkModeHint : Border
{
    public NetworkModeHint(NetworkModeController mode)
    {
        Name = "networkModeHint";
        HorizontalAlignment = HorizontalAlignment.Right;
        VerticalAlignment = VerticalAlignment.Top;
        Margin = new Thickness(0, 6, 210, 0);
        Width = 220;
        Padding = new Thickness(10);
        CornerRadius = new CornerRadius(9);
        BorderThickness = new Thickness(1);
        Cursor = new Cursor(StandardCursorType.Hand);
        this.Res(BackgroundProperty, "Surface").Res(BorderBrushProperty, "Accent");
        BoxShadow = BoxShadows.Parse("0 2 8 0 #22000000");
        Child = new StackPanel
        {
            Spacing = 3,
            Children =
            {
                Kit.Text("You're offline", 12, FontWeight.SemiBold),
                new TextBlock { Text = "Switch to Online here to reach outside servers.", FontSize = 11.5, TextWrapping = TextWrapping.Wrap }.Res(TextBlock.ForegroundProperty, "TextSecondary"),
            },
        };
        PointerPressed += (_, _) => mode.HideHint();
        void Update() => IsVisible = mode.HintShown;
        mode.Changed += Update;
        Update();
    }
}

/// In the response area when the request was held back by Offline: not an error, a choice.
public static class OfflinePanel
{
    public static Control Build(string reason, Action onSwitch)
    {
        var p = new StackPanel { Spacing = 10, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(24), MaxWidth = 460 };
        p.Name = "offlinePanel";
        p.Children.Add(Kit.Icon(NetIcons.WifiOff, 30).Res(PathIcon.ForegroundProperty, "Amber"));
        p.Children.Add(new TextBlock { Text = "You're offline", FontSize = 15, FontWeight = FontWeight.SemiBold, HorizontalAlignment = HorizontalAlignment.Center });
        p.Children.Add(new TextBlock { Text = reason, FontSize = 12.5, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        var b = Kit.Button("Switch to Online and send", Icons.Web, "primary", null, onSwitch);
        b.Name = "switchOnline";
        b.HorizontalAlignment = HorizontalAlignment.Center;
        b.Margin = new Thickness(0, 4, 0, 0);
        p.Children.Add(b);
        p.Children.Add(new TextBlock { Text = "Or keep working offline — requests to this PC and your local network still go.", FontSize = 11, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
        return p;
    }
}
