using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using Postix.Core;

namespace Postix.UI;

public static partial class UiCheck
{
    /// Offline by default: the pill, the three choices and both captions; a blocked request shows the panel and
    /// the hint; "Switch to Online and send" sends; the choice is saved encrypted and read back.
    static void NetworkModeChecks(string dir)
    {
        var wasOnline = NetworkMode.IsOnline;
        var keepProbe = NetworkMode.Probe;
        var keepShared = NetworkModeController.Shared;
        var settingsDir = Path.Combine(Path.GetTempPath(), "postix-ui-netmode-" + Guid.NewGuid().ToString("N"));
        try
        {
            foreach (var theme in new[] { "Light", "Dark" })
            {
                var dark = theme == "Dark";
                NetworkMode.IsOnline = false;
                var store = new AppSettingsStore(Path.Combine(settingsDir, "settings.bin"), new AesFileBox(new byte[32]));
                if (File.Exists(store.File)) File.Delete(store.File);
                var mode = NetworkModeController.Shared = new NetworkModeController(store);
                Expect(!mode.Online && !NetworkMode.IsOnline, $"network mode: Offline by default ({theme})");
                var (s, w, c, pay) = FeatureWindow(theme);
                var pill = w.GetVisualDescendants().OfType<NetworkModePill>().FirstOrDefault();
                Expect(pill != null && Texts(pill!).Contains("Offline"), "network mode: the pill shows Offline next to the environment");

                // A request to a remote host is held back: the panel, the Offline status, the hint at the pill
                s.OpenRequest(c, pay);
                var t = s.Selected!;
                var send = s.Send(t);
                for (int i = 0; i < 100 && !send.IsCompleted; i++) { Thread.Sleep(10); Pump(1); }
                Pump(4);
                Expect(NetworkMode.IsOfflineBlock(t.Execution?.Error) && Texts(w).Contains("You're offline") &&
                       w.GetVisualDescendants().OfType<Button>().Any(b => b.Name == "switchOnline"), "network mode: a blocked request shows the offline panel");
                Expect(mode.HintShown && w.GetVisualDescendants().OfType<NetworkModeHint>().Any(h => h.IsVisible), "network mode: the hint points at the pill");
                Shot(w, dir, $"30-offline-{theme.ToLowerInvariant()}");

                // The popover: three choices and the captions
                NetworkMode.Probe = () => Task.FromResult(true);
                mode.RunCheck();
                for (int i = 0; i < 50 && mode.Check == NetworkModeController.CheckState.Checking; i++) { Thread.Sleep(10); Pump(1); }
                var pop = new Window { Width = 360, Height = 260, Content = new NetworkModePopover(mode) };
                pop.Show(); Pump(4);
                Expect(pop.GetVisualDescendants().OfType<Button>().Count(b => b.Name?.StartsWith("networkChoice") == true) == 3 &&
                       Texts(pop).Contains("Network is available — you can work online and offline."), "network mode: three choices; network available caption");
                Shot(pop, dir, $"31-network-popover-{theme.ToLowerInvariant()}");
                pop.Close();
                NetworkMode.Probe = () => Task.FromResult(false);
                mode.RunCheck();
                for (int i = 0; i < 50 && mode.Check == NetworkModeController.CheckState.Checking; i++) { Thread.Sleep(10); Pump(1); }
                var pop2 = new Window { Width = 360, Height = 260, Content = new NetworkModePopover(mode) };
                pop2.Show(); Pump(4);
                Expect(Texts(pop2).Contains("No network — you can only work offline."), "network mode: no network caption");
                if (!dark) Shot(pop2, dir, "31-network-popover-none");
                pop2.Close();

                // "Switch to Online and send": switches, hides the hint, sends again (this time it is tried for real)
                NetworkMode.Probe = () => Task.FromResult(true);
                var sw = w.GetVisualDescendants().OfType<Button>().First(b => b.Name == "switchOnline");
                sw.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                for (int i = 0; i < 300 && (t.Running != null || NetworkMode.IsOfflineBlock(t.Execution?.Error)); i++) { Thread.Sleep(10); Pump(1); }
                Pump(3);
                Expect(mode.Online && NetworkMode.IsOnline && !mode.HintShown && !NetworkMode.IsOfflineBlock(t.Execution?.Error) && Texts(pill!).Contains("Online"),
                       "network mode: Switch to Online and send");
                if (!dark) Shot(w, dir, "32-online");

                // Saved encrypted; the next launch reads it
                var bytes = File.ReadAllBytes(store.File);
                Expect(Sealed.IsSealed(bytes) && new NetworkModeController(new AppSettingsStore(store.File, new AesFileBox(new byte[32]))).Online,
                       "network mode: Online saved encrypted and restored on restart");
                mode.SetOnline(false);
                Expect(!new NetworkModeController(new AppSettingsStore(store.File, new AesFileBox(new byte[32]))).Online, "network mode: back to Offline is remembered");
                w.Close(); Pump(2);
            }
        }
        finally
        {
            NetworkMode.Probe = keepProbe;
            NetworkModeController.Shared = keepShared;
            NetworkMode.IsOnline = wasOnline;
            try { Directory.Delete(settingsDir, true); } catch { }
        }
    }

    /// "+" asks HTTP or gRPC; Ctrl+T still makes an HTTP tab.
    static void NewTabChecks(string dir)
    {
        foreach (var theme in new[] { "Light", "Dark" })
        {
            var (s, w, _, _) = FeatureWindow(theme);
            var plus = w.GetVisualDescendants().OfType<Button>().FirstOrDefault(b => b.Name == "newTabPlus");
            Expect(plus != null, "new tab: + button");
            var menuWin = new Window { Width = 310, Height = 150, Content = new NewTabMenu(s, () => { }) };
            menuWin.Show(); Pump(4);
            Expect(Texts(menuWin).Contains("HTTP Request") && Texts(menuWin).Contains("gRPC Request") && Texts(menuWin).Contains("Ctrl+T"), "new tab: HTTP and gRPC offered");
            Shot(menuWin, dir, $"33-new-tab-menu-{theme.ToLowerInvariant()}");
            var before = s.Tabs.Count;
            var http = menuWin.GetVisualDescendants().OfType<Border>().First(b => b.Name == "newTabHTTP");
            http.RaiseEvent(new Avalonia.Input.PointerPressedEventArgs(http, new Avalonia.Input.Pointer(0, Avalonia.Input.PointerType.Mouse, true), menuWin,
                default, 0, new Avalonia.Input.PointerPointProperties(Avalonia.Input.RawInputModifiers.LeftMouseButton, Avalonia.Input.PointerUpdateKind.LeftButtonPressed), default));
            Pump(2);
            Expect(s.Tabs.Count == before + 1 && s.Selected?.Kind == TabKind.Request, "new tab: HTTP Request opens a request tab");
            menuWin.Close();
            w.Close(); Pump(2);
        }
    }
}
