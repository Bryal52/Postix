using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using Postix.Core;

namespace Postix.UI;

public static partial class UiCheck
{
    /// Settings → Certificates & Proxy: empty state, a certificate row with its status, the custom proxy form;
    /// hosts reach network.json, passwords only the encrypted vault. No certificate is imported here.
    static void NetworkChecks(string dir)
    {
        foreach (var theme in new[] { "Light", "Dark" })
        {
            var (s, w, _, _) = FeatureWindow(theme);
            var tmp = Path.Combine(Path.GetTempPath(), "postix-ui-net-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(tmp);
            try
            {
                var vault = new MemoryVault();
                var file = Path.Combine(tmp, "network.json");
                var cfg = new NetworkConfig(file, vault);
                var fw = new FeaturesWindow(s, w, "Certificates & Proxy", cfg);
                fw.Show(); Pump(5);
                Expect(fw.Section == "Certificates & Proxy" && Texts(fw).Contains("No certificates yet.") && Texts(fw).Contains("System proxy"), $"network ui: empty — no certificates, system proxy ({theme})");
                Shot(fw, dir, $"26-network-empty-{theme.ToLowerInvariant()}");

                fw.GetVisualDescendants().OfType<Button>().First(b => b.Name == "addCertificate").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                Pump(3);
                Expect(fw.Network.HostBoxes.Count == 1 && cfg.Settings.Certificates.Count == 1, "network ui: Add Certificate shows a row");
                fw.Network.HostBoxes[0].Text = "*.bank.test:8443"; Pump(1);
                var notP12 = Path.Combine(tmp, "client.p12"); File.WriteAllText(notP12, "not a certificate");
                var keepPick = NetworkView.PickFile;
                NetworkView.PickFile = _ => Task.FromResult<string?>(notP12);
                fw.GetVisualDescendants().OfType<Button>().First(b => ToolTip.GetTip(b) as string == "Choose a .pfx or .p12 file").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                for (int i = 0; i < 5; i++) Pump(1);
                NetworkView.PickFile = keepPick;
                var id = cfg.Settings.Certificates[0].Id;
                var pass = fw.GetVisualDescendants().OfType<TextBox>().First(b => b.Watermark as string == "File password");
                pass.Text = "file-secret"; Pump(2);
                Expect(cfg.Settings.Certificates[0].Host == "*.bank.test:8443" && cfg.Settings.Certificates[0].Path == notP12 && vault.Get("cert." + id) == "file-secret",
                    "network ui: host and file saved, the password goes to the vault");
                Expect(fw.Network.StatusLines.FirstOrDefault()?.Text?.Contains("not a .pfx") == true, "network ui: a wrong file is explained on the row");

                fw.Network.SetProxyMode(ProxyMode.custom); Pump(3);
                TextBox Box(string name) => fw.GetVisualDescendants().OfType<TextBox>().First(b => b.Name == name);
                Box("proxyHost").Text = "proxy.corp.test";
                Box("proxyPort").Text = "3128";
                Box("proxyUser").Text = "alice";
                Box("proxyBypass").Text = "intranet.test, *.corp.test";
                Box("proxyPassword").Text = "proxy-secret";
                Pump(3);
                var saved = File.ReadAllText(file);
                Expect(cfg.Settings.Proxy is { Mode: ProxyMode.custom, Host: "proxy.corp.test", Port: 3128, Username: "alice" } && saved.Contains("proxy.corp.test")
                       && !saved.Contains("proxy-secret") && !saved.Contains("file-secret") && vault.Get("proxy.password") == "proxy-secret",
                    "network ui: network.json has the hosts but no passwords");
                Shot(fw, dir, $"27-network-{theme.ToLowerInvariant()}");
                fw.ShowSection("Features"); Pump(2);
                Expect(fw.Switches.Count == 3 + Feature.All.Length && Texts(fw).Contains("Encrypt data files"), "network ui: the Features section is still there");
                fw.ShowSection("Certificates & Proxy"); Pump(2);
                fw.GetVisualDescendants().OfType<Button>().First(b => ToolTip.GetTip(b) as string == "Remove this certificate and its password").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                Pump(2);
                Expect(cfg.Settings.Certificates.Count == 0 && vault.Get("cert." + id) == null, "network ui: removing the row removes its password");
                fw.Close();
            }
            finally { try { Directory.Delete(tmp, true); } catch { } }
            w.Close(); Pump(2);
        }
    }
}
