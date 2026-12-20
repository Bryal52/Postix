using System.Net;
using System.Net.Sockets;
using System.Text;

namespace Postix.Core;

/// Offline (the app's default): only this PC and the local network are reached; Online sends everywhere.
/// The same cases as the Mac's NetworkModeTests.
public static partial class SelfTest
{
    static async Task NetworkModeTests()
    {
        var wasOnline = NetworkMode.IsOnline;
        NetworkMode.IsOnline = false;
        try
        {
            string[] local = ["localhost", "LOCALHOST", "api.localhost", "printer.local", "nas", "127.0.0.1", "127.8.9.10", "10.0.0.5", "172.16.0.1",
                "172.31.255.255", "192.168.1.20", "169.254.3.4", "0.0.0.0", "::1", "[::1]", "::", "fd12:3456::1", "fc00::1",
                "fe80::1", "fe80::1%en0", "::ffff:192.168.1.1", "[::ffff:127.0.0.1]", "localhost."];
            string[] remote = ["api.bank.test", "example.com", "8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.0.1", "11.0.0.1", "169.255.0.1",
                "2001:4860:4860::8888", "[2a00:1450::1]", "::ffff:8.8.8.8", "localhost.evil.com", "127.0.0.1.nip.io", "1.2.3"];
            Check(local.All(NetworkMode.IsLocal), "offline: local hosts: " + string.Join(", ", local.Where(h => !NetworkMode.IsLocal(h))));
            Check(!remote.Any(NetworkMode.IsLocal), "offline: remote hosts: " + string.Join(", ", remote.Where(NetworkMode.IsLocal)));
            Check(NetworkMode.BlockReason("api.bank.test") == "Postix is Offline, so it doesn't send requests to api.bank.test. Switch to Online (top right) to send it.",
                "offline: the reason says what to do");
            Check(NetworkMode.IsOfflineBlock(NetworkMode.BlockReason("x.com")) && !NetworkMode.IsOfflineBlock("Could not connect"), "offline: the block is recognizable");
            NetworkMode.IsOnline = true;
            Check(NetworkMode.BlockReason("api.bank.test") == null, "online: nothing blocked");
            NetworkMode.IsOnline = false;

            // The send path refuses before connecting; 127.0.0.1 still works Offline. A listener counts connections.
            var listener = new TcpListener(IPAddress.Loopback, 0);
            listener.Start();
            var port = ((IPEndPoint)listener.LocalEndpoint).Port;
            var accepted = 0;
            var serving = Task.Run(async () =>
            {
                while (true)
                {
                    TcpClient c;
                    try { c = await listener.AcceptTcpClientAsync(); } catch { return; }
                    Interlocked.Increment(ref accepted);
                    _ = Task.Run(async () =>
                    {
                        using var _c = c;
                        var st = c.GetStream();
                        var buf = new byte[4096];
                        try { await st.ReadAsync(buf); await st.WriteAsync(Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")); } catch { }
                    });
                }
            });
            var blockedHint = 0;
            void OnBlocked() => Interlocked.Increment(ref blockedHint);
            NetworkMode.OnBlocked += OnBlocked;
            async Task<string> Send(string url)
            {
                try { return "status " + (await Http.Send(new ResolvedRequest { Method = "GET", Url = new Uri(url), TimeoutMs = 5000 }, default)).Status; }
                catch (SendException e) { return e.Message; }
            }
            var t0 = DateTime.UtcNow;
            var blocked = await Send($"http://api.bank.test:{port}/pay");
            Check(NetworkMode.IsOfflineBlock(blocked) && blocked.Contains("api.bank.test") && DateTime.UtcNow - t0 < TimeSpan.FromSeconds(1), "offline: a remote request is refused at once: " + blocked);
            Check(await Send($"http://127.0.0.1:{port}/ok") == "status 200", "offline: this PC still answers");
            Check(accepted == 1, $"offline: only the local request connected ({accepted})");
            Check(NetworkMode.IsOfflineBlock(await Send("https://8.8.8.8/")), "offline: a public IP is refused");
            Check(blockedHint >= 2, "offline: every block asks the app to show the hint");
            NetworkMode.OnBlocked -= OnBlocked;

            // pm.sendRequest goes through the same path
            var store = new VariableStore();
            var o = await Task.Run(() => ScriptRunner.Run(true, "pm.sendRequest('https://api.bank.test/token', (e, r) => pm.environment.set('err', e ? String(e.message || e) : 'none'));",
                ScriptRequest.From(new RequestSpec { Url = $"http://127.0.0.1:{port}/" }), null, new(), store, new(), default));
            Check(NetworkMode.IsOfflineBlock(store.Get(VarScope.environment, "err")), "offline: pm.sendRequest gets the reason: " + (store.Get(VarScope.environment, "err") ?? o.Error ?? "nil"));

            // Online: the same kind of host is tried for real (it doesn't exist, so DNS fails — but it was sent)
            NetworkMode.IsOnline = true;
            var online = await Send("http://postix-online-check.invalid/");
            Check(!NetworkMode.IsOfflineBlock(online) && online.Contains("Could not find host"), "online: requests leave the PC: " + online);
            NetworkMode.IsOnline = false;
            listener.Stop();

            // OAuth sign-in refuses before opening the browser
            var opened = false;
            var keepOpen = OAuthBrowser.Open;
            OAuthBrowser.Open = _ => { opened = true; return false; };
            string? oauthErr = null;
            try { await OAuthBrowser.SignIn(new Auth { Type = AuthType.oauth2, OAuthAuthUrl = "https://id.bank.test/authorize", OAuthTokenUrl = "https://id.bank.test/token", OAuthCallbackUrl = "http://127.0.0.1:1/cb", OAuthClientId = "c" }, new OAuthTokenStore(), true, null, default); }
            catch (Exception e) { oauthErr = e.Message; }
            OAuthBrowser.Open = keepOpen;
            Check(!opened && NetworkMode.IsOfflineBlock(oauthErr), "offline: OAuth sign-in doesn't open the browser: " + oauthErr);

            // The network check is injectable and never hits the internet here
            var keep = NetworkMode.Probe;
            NetworkMode.Probe = () => Task.FromResult(true);
            Check(await NetworkMode.CheckNetwork(), "network check: available");
            NetworkMode.Probe = () => Task.FromResult(false);
            Check(!await NetworkMode.CheckNetwork(), "network check: not available");
            NetworkMode.Probe = keep;

            // The choice is remembered in an always-encrypted settings file
            var dir = Path.Combine(Path.GetTempPath(), "postix-settings-" + Guid.NewGuid());
            Directory.CreateDirectory(dir);
            try
            {
                var file = Path.Combine(dir, "settings.bin");
                var key = new AesFileBox(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
                var st = new AppSettingsStore(file, key);
                Check(!st.Load().Online, "settings: Offline when nothing is saved");
                Check(st.Save(new() { Online = true }), "settings: saved");
                var bytes = File.ReadAllBytes(file);
                Check(Sealed.IsSealed(bytes) && !Encoding.UTF8.GetString(bytes).Contains("nline"), "settings: the file is encrypted");
                Check(new AppSettingsStore(file, key).Load().Online, "settings: Online restored on the next launch");
                var other = new AppSettingsStore(file, new AesFileBox(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32)));
                Check(!other.Load().Online && !File.Exists(file) && other.Problem?.Contains("settings-unreadable-") == true, "settings: unreadable → Offline, the file set aside");
                Check(Directory.GetFiles(dir, "settings-unreadable-*").Length == 1, "settings: the unreadable file is kept");
                File.WriteAllText(file, "{\"Online\":true}");
                Check(!new AppSettingsStore(file, key).Load().Online, "settings: a plain (unencrypted) file is not trusted");
            }
            finally { try { Directory.Delete(dir, true); } catch { } }
        }
        finally { NetworkMode.IsOnline = wasOnline; }
    }
}
