using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace Postix.Core;

/// Settings → Certificates & Proxy (the same checks as NetworkTests.swift, without proxy logins: never run a 407 proxy in tests).
/// Client certificates and HTTPS tunnels need a TLS server; that part runs on Windows only (no keychain on a Mac test build).
public static partial class SelfTest
{
    static async Task NetworkTests()
    {
        var keep = NetworkConfig.Shared;
        try { await NetworkChecks(); }
        finally { NetworkConfig.Shared = keep; }
    }

    static async Task NetworkChecks()
    {
        // Matching
        var c = new ClientCertificate { Host = "*.bank.test:8443", Path = "/x.p12" };
        Check(c.Matches("api.bank.test", 8443) && !c.Matches("api.bank.test", 443) && !c.Matches("bank.test.evil", 8443), "network: wildcard certificate host with port");
        Check(new ClientCertificate { Host = "https://API.test/" }.Matches("api.test", 443), "network: host typed as a URL still matches");
        Check(!new ClientCertificate { Host = "api.test", Enabled = false }.Matches("api.test", null), "network: a switched-off certificate is not used");

        // Proxy modes
        var cfg0 = new NetworkConfig(null, new MemoryVault());
        Check(cfg0.Proxy() == null, "network: system proxy keeps the Windows settings");
        var s0 = cfg0.Settings; s0.Proxy.Mode = ProxyMode.custom; s0.Proxy.Host = "proxy.test"; s0.Proxy.Port = 3128; s0.Proxy.Bypass = "intranet.test, *.corp.test"; s0.Proxy.ForHttp = false;
        cfg0.Settings = s0;
        var px = cfg0.Proxy();
        Check(px?.GetProxy(new Uri("https://api.test/"))?.ToString() == "http://proxy.test:3128/" && px.IsBypassed(new Uri("http://api.test/"))
              && px.IsBypassed(new Uri("https://x.corp.test/")) && px.IsBypassed(new Uri("https://localhost/")) && !px.IsBypassed(new Uri("https://corp.test.evil/")),
            "network: custom proxy for HTTPS only, with bypass list and localhost");

        // Settings file holds no passwords; the vault file is encrypted
        var dir = Path.Combine(Path.GetTempPath(), "postix-net-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            var vault = new BoxVault(Path.Combine(dir, "network-secrets.bin"), AesFileBox.ForDirectory(dir));
            var file = Path.Combine(dir, "network.json");
            var cfg = new NetworkConfig(file, vault);
            var s = new NetworkSettings { Certificates = { new ClientCertificate { Host = "localhost", Path = "/nowhere.p12" } } };
            s.Proxy.Username = "alice";
            cfg.Settings = s;
            cfg.SetPassphrase("pass-in-vault", s.Certificates[0].Id);
            cfg.ProxyPassword = "proxy-pass-in-vault";
            var saved = File.ReadAllText(file);
            var secrets = Encoding.UTF8.GetString(File.ReadAllBytes(Path.Combine(dir, "network-secrets.bin")));
            Check(saved.Contains("/nowhere.p12") && !saved.Contains("pass-in-vault") && vault.All.Count == 2 && !secrets.Contains("pass-in-vault"),
                "network: passwords go to the encrypted vault, not network.json");
            var again = new NetworkConfig(file, new BoxVault(Path.Combine(dir, "network-secrets.bin"), AesFileBox.ForDirectory(dir)));
            Check(Json.Write(again.Settings) == Json.Write(s) && again.ProxyPassword == "proxy-pass-in-vault" && again.Passphrase(s.Certificates[0].Id) == "pass-in-vault", "network: settings and passwords load back");
            cfg.RemoveCertificate(s.Certificates[0].Id);
            Check(cfg.Settings.Certificates.Count == 0 && vault.All.Count == 1, "network: removing a certificate removes its password");

            // Certificate files: missing, not PKCS#12, a real one (read without importing it)
            var missing = Path.Combine(dir, "missing.p12");
            Check(Throws(() => NetworkConfig.Load(missing, "", "api.test"), "can't read"), "network: unreadable certificate file is explained");
            var notP12 = Path.Combine(dir, "ca.pem"); File.WriteAllText(notP12, "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n");
            Check(Throws(() => NetworkConfig.Load(notP12, "", "api.test"), "not a .pfx"), "network: a non-PKCS#12 file is explained");
            // A PKCS#12 header (SEQUENCE, INTEGER 3); on Windows also a real .pfx made in memory
            var header = new byte[] { 0x30, 0x82, 0x0A, 0x00, 0x02, 0x01, 0x03, 0x30, 0x80 };
            Check(NetworkConfig.LooksLikePkcs12(header) && !NetworkConfig.LooksLikePkcs12(Encoding.UTF8.GetBytes("{\"not\":\"p12\"}"))
                  && (!OperatingSystem.IsWindows() || NetworkConfig.LooksLikePkcs12(TestCertificates("postix-client", "pfx-pass").pfx)), "network: PKCS#12 recognised by its header");

            // Proxy on 127.0.0.1: plain HTTP is forwarded by the proxy, bypassed hosts skip it, a dead proxy is explained
            using var proxy = new TestProxy();
            var pc = new NetworkConfig(null, new MemoryVault());
            var ps = pc.Settings; ps.Proxy.Mode = ProxyMode.custom; ps.Proxy.Host = "127.0.0.1"; ps.Proxy.Port = proxy.Port; pc.Settings = ps;
            NetworkConfig.Shared = pc;
            async Task<string> Get(string url, int timeout = 10_000)
            {
                try { return "status " + (await Http.Send(new ResolvedRequest { Method = "GET", Url = new Uri(url), TimeoutMs = timeout }, default)).Status; }
                catch (Exception e) { return e.Message; }
            }
            // *.postix-proxy.test does not exist: only the proxy can answer for it
            var plain = await Get("http://api.postix-proxy.test/hello");
            Check(plain == "status 200" && proxy.Seen.Any(x => x.StartsWith("GET http://api.postix-proxy.test/hello")), "network: HTTP goes through the proxy: " + plain);
            var before = proxy.Seen.Count;
            ps.Proxy.Bypass = "*.postix-proxy.test"; pc.Settings = ps;
            var bypassed = await Get("http://api.postix-proxy.test/hello");
            Check(proxy.Seen.Count == before && bypassed.Contains("Could not find host"), "network: bypassed hosts skip the proxy: " + bypassed);
            ps.Proxy.Bypass = ""; ps.Proxy.Mode = ProxyMode.none; pc.Settings = ps;
            var direct = await Get("http://api.postix-proxy.test/hello");
            Check(proxy.Seen.Count == before && direct.Contains("Could not find host"), "network: No proxy goes straight to the server");
            ps.Proxy.Mode = ProxyMode.custom; ps.Proxy.Port = FreeTcpPort(); pc.Settings = ps;
            var down = await Get("http://api.postix-proxy.test/hello");
            Check(down.Contains("Could not reach the proxy"), "network: proxy not running is explained: " + down);
            NetworkConfig.Shared = null;

            if (!OperatingSystem.IsWindows()) { Console.WriteLine("  note: mTLS and HTTPS-tunnel checks run on Windows only"); return; }

            // mTLS: a server that demands a client certificate (Windows)
            var (serverCert, _) = TestCertificates("localhost", "");
            var (clientCert, pfx) = TestCertificates("postix-client", "pfx-pass");
            var pfxPath = Path.Combine(dir, "client.pfx"); File.WriteAllBytes(pfxPath, pfx);
            using var tls = new TestTlsServer(serverCert, requireClient: true, expectedClient: clientCert.Thumbprint);
            var url = $"https://localhost:{tls.Port}/";
            async Task<string> Tls(NetworkConfig? n, string u)
            {
                NetworkConfig.Shared = n;
                try { return "status " + (await Http.Send(new ResolvedRequest { Method = "GET", Url = new Uri(u), VerifySsl = false, TimeoutMs = 10_000 }, default)).Status; }
                catch (Exception e) { return e.Message; }
                finally { NetworkConfig.Shared = null; }
            }
            var noCert = await Tls(new NetworkConfig(null, new MemoryVault()), url);
            Check(noCert.Contains("client certificate") && noCert.Contains("Settings"), "network: no certificate → clear message: " + noCert);
            var mt = new NetworkConfig(null, new MemoryVault());
            var row = new ClientCertificate { Host = "localhost:" + tls.Port, Path = pfxPath };
            mt.Settings = new NetworkSettings { Certificates = { row } };
            mt.SetPassphrase("pfx-pass", row.Id);
            Check(await Tls(mt, url) == "status 200", "network: with the client certificate the mTLS server answers 200");
            mt.SetPassphrase("wrong", row.Id);
            var wrong = await Tls(mt, url);
            Check(wrong.Contains("wrong password"), "network: wrong certificate password is explained: " + wrong);
        }
        finally { try { Directory.Delete(dir, true); } catch { } }
    }

    static bool Throws(Action f, string text) { try { f(); return false; } catch (Exception e) { return e.Message.Contains(text); } }

    static int FreeTcpPort() { var l = new TcpListener(IPAddress.Loopback, 0); l.Start(); var p = ((IPEndPoint)l.LocalEndpoint).Port; l.Stop(); return p; }

    /// A self-signed certificate made in memory, and the same as a password-protected .pfx.
    static (X509Certificate2 cert, byte[] pfx) TestCertificates(string name, string password)
    {
        using var key = RSA.Create(2048);
        var req = new CertificateRequest("CN=" + name, key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        if (name == "localhost")
        {
            var san = new SubjectAlternativeNameBuilder(); san.AddDnsName("localhost");
            req.CertificateExtensions.Add(san.Build());
        }
        var cert = req.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(7));
        var pfx = cert.Export(X509ContentType.Pfx, password);
        return (cert, pfx);
    }

    /// A tiny forward proxy on 127.0.0.1: answers absolute-URI requests itself (200 "proxied"), records request lines.
    sealed class TestProxy : IDisposable
    {
        readonly TcpListener l = new(IPAddress.Loopback, 0);
        public int Port { get; }
        public List<string> Seen { get; } = new();
        readonly CancellationTokenSource stop = new();
        public TestProxy()
        {
            l.Start(); Port = ((IPEndPoint)l.LocalEndpoint).Port;
            _ = Task.Run(async () =>
            {
                while (!stop.IsCancellationRequested)
                {
                    TcpClient c; try { c = await l.AcceptTcpClientAsync(stop.Token); } catch { return; }
                    _ = Task.Run(async () =>
                    {
                        using var cc = c; var s = cc.GetStream();
                        var buf = new byte[8192]; var sb = new StringBuilder();
                        while (!sb.ToString().Contains("\r\n\r\n")) { int n; try { n = await s.ReadAsync(buf); } catch { return; } if (n <= 0) return; sb.Append(Encoding.ASCII.GetString(buf, 0, n)); }
                        lock (Seen) Seen.Add(sb.ToString().Split("\r\n")[0]);
                        var body = "proxied";
                        await s.WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 200 OK\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n{body}"));
                    });
                }
            });
        }
        public void Dispose() { stop.Cancel(); l.Stop(); }
    }

    /// An HTTPS server that can demand a client certificate (Windows: SslStream with a certificate made in memory).
    sealed class TestTlsServer : IDisposable
    {
        readonly TcpListener l = new(IPAddress.Loopback, 0);
        public int Port { get; }
        readonly CancellationTokenSource stop = new();
        public TestTlsServer(X509Certificate2 cert, bool requireClient, string? expectedClient)
        {
            // Schannel wants the key in a store-backed form: round-trip through PFX
            var server = X509CertificateLoader.LoadPkcs12(cert.Export(X509ContentType.Pfx, ""), "", X509KeyStorageFlags.Exportable);
            l.Start(); Port = ((IPEndPoint)l.LocalEndpoint).Port;
            _ = Task.Run(async () =>
            {
                while (!stop.IsCancellationRequested)
                {
                    TcpClient c; try { c = await l.AcceptTcpClientAsync(stop.Token); } catch { return; }
                    _ = Task.Run(async () =>
                    {
                        using var cc = c;
                        using var ssl = new SslStream(cc.GetStream(), false, (_, crt, _, _) => !requireClient || (crt != null && (expectedClient == null || new X509Certificate2(crt).Thumbprint == expectedClient)));
                        try
                        {
                            await ssl.AuthenticateAsServerAsync(new SslServerAuthenticationOptions { ServerCertificate = server, ClientCertificateRequired = requireClient });
                            var buf = new byte[8192]; await ssl.ReadAsync(buf);
                            await ssl.WriteAsync(Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"));
                        }
                        catch { }
                    });
                }
            });
        }
        public void Dispose() { stop.Cancel(); l.Stop(); }
    }
}
