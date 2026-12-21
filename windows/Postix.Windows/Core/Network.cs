using System.Net;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace Postix.Core;

/// A client certificate (mTLS) for one host: a .pfx / .p12 file. Its password is kept encrypted (DPAPI), never in the file.
public sealed class ClientCertificate
{
    public Guid Id { get; set; } = Guid.NewGuid();
    /// "api.bank.test", "*.bank.test", optionally with ":port".
    public string Host { get; set; } = "";
    /// Path to the .pfx / .p12 file.
    public string Path { get; set; } = "";
    public bool Enabled { get; set; } = true;

    /// The host pattern and the port, if one was given ("api.test:8443" → ("api.test", 8443)).
    public (string host, int? port) Pattern()
    {
        var h = Host.Trim().ToLowerInvariant();
        foreach (var p in new[] { "https://", "http://" }) if (h.StartsWith(p)) h = h[p.Length..];
        var slash = h.IndexOf('/');
        if (slash >= 0) h = h[..slash];
        var colon = h.LastIndexOf(':');
        if (colon >= 0 && int.TryParse(h[(colon + 1)..], out var port)) return (h[..colon], port);
        return (h, null);
    }

    /// Exact host, or "*.domain" for any subdomain of it; the port must match when one is given.
    public bool Matches(string host, int? port)
    {
        var (h, p) = Pattern();
        if (!Enabled || h.Length == 0) return false;
        if (p is int pp && port is int rp && pp != rp) return false;
        host = host.ToLowerInvariant();
        return h.StartsWith("*.") ? host.EndsWith(h[1..]) : host == h;
    }
}

public enum ProxyMode { system, none, custom }

public sealed class ProxySettings
{
    public ProxyMode Mode { get; set; } = ProxyMode.system;
    public string Host { get; set; } = "";
    public int Port { get; set; } = 8080;
    /// Which traffic goes through the custom proxy (as Postman's "Proxy type" boxes).
    public bool ForHttp { get; set; } = true;
    public bool ForHttps { get; set; } = true;
    /// Basic login to the proxy; the password is kept encrypted apart.
    public string Username { get; set; } = "";
    /// Hosts that skip the proxy, comma separated: "intranet.test, *.corp.test". localhost always does.
    public string Bypass { get; set; } = "";

    public static string Title(ProxyMode m) => m switch { ProxyMode.system => "System proxy", ProxyMode.none => "No proxy", _ => "Custom proxy" };

    public static readonly string[] AlwaysBypassed = { "localhost", "127.0.0.1", "::1" };

    public List<string> BypassList()
    {
        var mine = Bypass.Split(new[] { ',', ';', '\n' }, StringSplitOptions.RemoveEmptyEntries).Select(x => x.Trim()).Where(x => x.Length > 0);
        return AlwaysBypassed.Concat(mine.Where(x => !AlwaysBypassed.Contains(x))).ToList();
    }

    public bool IsBypassed(string host)
    {
        host = host.ToLowerInvariant().Trim('[', ']');
        return BypassList().Any(p =>
        {
            var b = p.ToLowerInvariant();
            if (b.StartsWith("*.")) return host.EndsWith(b[1..]);
            if (b.StartsWith('.')) return host.EndsWith(b);
            return host == b;
        });
    }
}

public sealed class NetworkSettings
{
    public List<ClientCertificate> Certificates { get; set; } = new();
    public ProxySettings Proxy { get; set; } = new();
}

/// Where secrets of the network settings live (certificate and proxy passwords).
public interface ISecretVault
{
    string? Get(string key);
    void Set(string key, string value);
    void Remove(string key);
    IReadOnlyDictionary<string, string> All { get; }
}

public sealed class MemoryVault : ISecretVault
{
    readonly Dictionary<string, string> d = new();
    public string? Get(string key) { lock (d) return d.TryGetValue(key, out var v) ? v : null; }
    public void Set(string key, string value) { lock (d) d[key] = value; }
    public void Remove(string key) { lock (d) d.Remove(key); }
    public IReadOnlyDictionary<string, string> All { get { lock (d) return new Dictionary<string, string>(d); } }
}

/// Secrets in one small file, encrypted for the Windows user (DPAPI; AES with a key file in developer builds).
public sealed class BoxVault(string file, ISecretBox box) : ISecretVault
{
    Dictionary<string, string>? cache;
    Dictionary<string, string> Load()
    {
        if (cache != null) return cache;
        try { cache = File.Exists(file) && box.Unprotect(File.ReadAllBytes(file)) is { } p ? Json.Read<Dictionary<string, string>>(Encoding.UTF8.GetString(p)) ?? new() : new(); }
        catch { cache = new(); }
        return cache;
    }
    void Save() { try { AtomicFile.Write(file, box.Protect(Encoding.UTF8.GetBytes(Json.Write(Load(), false)))); } catch (Exception e) { Log.Error("network", "Could not save passwords: " + e.Message); } }
    public string? Get(string key) { lock (this) return Load().TryGetValue(key, out var v) ? v : null; }
    public void Set(string key, string value) { lock (this) { Load()[key] = value; Save(); } }
    public void Remove(string key) { lock (this) { if (Load().Remove(key)) Save(); } }
    public IReadOnlyDictionary<string, string> All { get { lock (this) return new Dictionary<string, string>(Load()); } }
}

public sealed class CertificateException(string message) : Exception(message);

/// Settings → Certificates & Proxy, as every request sees them: Send, Runner, OAuth, pm.sendRequest.
/// Saved to network.json next to the workspace (hosts, paths, proxy address); passwords go to the encrypted vault.
public sealed class NetworkConfig
{
    /// The app's settings; null = system proxy, no certificates (tests and the UI check).
    public static NetworkConfig? Shared { get; set; }

    public string? File { get; }
    public ISecretVault Vault { get; }
    readonly object gate = new();
    NetworkSettings current;
    int gen;
    readonly Dictionary<string, X509Certificate2> identities = new();

    public NetworkConfig(string? file, ISecretVault vault)
    {
        File = file; Vault = vault;
        try { current = file != null && System.IO.File.Exists(file) ? Json.Read<NetworkSettings>(System.IO.File.ReadAllText(file)) ?? new() : new(); }
        catch { current = new(); }
    }

    /// A copy of the settings; assigning saves the file and makes the next request use them.
    public NetworkSettings Settings
    {
        get { lock (gate) return Json.Clone(current); }
        set
        {
            lock (gate)
            {
                if (Json.Write(value, false) == Json.Write(current, false)) return;
                current = Json.Clone(value); gen++; identities.Clear();
            }
            Save();
        }
    }

    /// Bumped on every change: HTTP clients are rebuilt.
    public int Generation { get { lock (gate) return gen; } }

    void Save()
    {
        if (File == null) return;
        try
        {
            System.IO.Directory.CreateDirectory(System.IO.Path.GetDirectoryName(File)!);
            AtomicFile.Write(File, Encoding.UTF8.GetBytes(Json.Write(Settings)));
        }
        catch (Exception e) { Log.Error("network", "Could not save network settings: " + e.Message); }
    }

    /// Whether a request to url goes through the custom proxy (not bypassed, its scheme switched on).
    public bool ViaCustomProxy(Uri url)
    {
        var p = Settings.Proxy;
        if (p.Mode != ProxyMode.custom || p.Host.Trim().Length == 0) return false;
        var https = url.Scheme == Uri.UriSchemeHttps;
        if (!(https ? p.ForHttps : p.ForHttp)) return false;
        return !p.IsBypassed(url.Host);
    }

    // MARK: Secrets

    static string CertKey(Guid id) => "cert." + id;
    const string ProxyKey = "proxy.password";

    public string Passphrase(Guid id) => Vault.Get(CertKey(id)) ?? "";

    public void SetPassphrase(string value, Guid id)
    {
        lock (gate) { identities.Clear(); gen++; }
        if (value.Length == 0) Vault.Remove(CertKey(id)); else Vault.Set(CertKey(id), value);
    }

    public string ProxyPassword
    {
        get => Vault.Get(ProxyKey) ?? "";
        set { lock (gate) gen++; if (value.Length == 0) Vault.Remove(ProxyKey); else Vault.Set(ProxyKey, value); }
    }

    /// Takes a certificate row out, with its password.
    public void RemoveCertificate(Guid id)
    {
        Vault.Remove(CertKey(id));
        var s = Settings;
        s.Certificates.RemoveAll(c => c.Id == id);
        Settings = s;
    }

    // MARK: Client certificates

    public ClientCertificate? Certificate(string host, int? port) => Settings.Certificates.FirstOrDefault(c => c.Matches(host, port));

    /// The certificate to answer a client-certificate request with; null when no row matches the host.
    public X509Certificate2? Identity(string host, int? port)
    {
        if (Certificate(host, port) is not { } cert) return null;
        var path = Environment.ExpandEnvironmentVariables(cert.Path);
        var mtime = System.IO.File.Exists(path) ? System.IO.File.GetLastWriteTimeUtc(path).Ticks : 0;
        var key = $"{cert.Id}|{path}|{mtime}";
        lock (gate) if (identities.TryGetValue(key, out var hit)) return hit;
        var id = Load(path, Passphrase(cert.Id), host);
        lock (gate) identities[key] = id;
        return id;
    }

    /// Opens a PKCS#12 file; throws CertificateException with a reason a person can act on.
    public static X509Certificate2 Load(string path, string passphrase, string host)
    {
        byte[] data;
        try { data = System.IO.File.ReadAllBytes(path); }
        catch { throw new CertificateException($"Client certificate for {host}: can't read {path}. Check the path in Settings → Certificates & Proxy."); }
        if (!LooksLikePkcs12(data)) throw new CertificateException($"Client certificate {path} is not a .pfx / .p12 file (PKCS#12).");
        X509Certificate2 c;
        // Windows (Schannel) can't sign a TLS client login with an ephemeral key: the key goes to the user's key store,
        // without PersistKeySet, so it is removed again when the certificate is released.
        try { c = X509CertificateLoader.LoadPkcs12(data, passphrase, OperatingSystem.IsWindows() ? X509KeyStorageFlags.UserKeySet : X509KeyStorageFlags.DefaultKeySet); }
        catch (CryptographicException) { throw new CertificateException($"Client certificate for {host}: wrong password. Fix it in Settings → Certificates & Proxy."); }
        if (!c.HasPrivateKey) throw new CertificateException($"Client certificate {path} has no private key in it.");
        return c;
    }

    /// A PKCS#12 file is a DER SEQUENCE whose first element is INTEGER 3 (the version); read without importing it.
    public static bool LooksLikePkcs12(byte[] d)
    {
        if (d.Length < 8 || d[0] != 0x30) return false;
        int i = 1;
        if ((d[i] & 0x80) != 0) i += 1 + (d[i] & 0x7F); else i += 1;
        return i + 2 < d.Length && d[i] == 0x02 && d[i + 1] == 0x01 && d[i + 2] == 0x03;
    }

    /// For SocketsHttpHandler: null = keep the system proxy.
    public IWebProxy? Proxy()
    {
        var p = Settings.Proxy;
        return p.Mode switch
        {
            ProxyMode.custom when p.Host.Trim().Length > 0 && p.Port is >= 1 and <= 65535 => new CustomProxy(p, ProxyPassword),
            _ => null,
        };
    }

    /// The custom proxy for the schemes switched on, except bypassed hosts; Basic login when a username is set.
    sealed class CustomProxy(ProxySettings p, string password) : IWebProxy
    {
        readonly Uri address = new($"http://{p.Host.Trim()}:{p.Port}");
        public ICredentials? Credentials { get; set; } = p.Username.Length > 0 ? new NetworkCredential(p.Username, password) : null;
        public Uri? GetProxy(Uri destination) => IsBypassed(destination) ? null : address;
        public bool IsBypassed(Uri host) => !(host.Scheme == Uri.UriSchemeHttps ? p.ForHttps : p.ForHttp) || p.IsBypassed(host.Host);
    }
}
