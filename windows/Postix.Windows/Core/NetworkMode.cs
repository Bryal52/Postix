using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;

namespace Postix.Core;

/// Online / Offline. Offline (the default): only local destinations — this PC, the local network — are reached
/// until the user switches to Online. The choice is saved encrypted (AppSettingsStore).
public static class NetworkMode
{
    static readonly object Gate = new();
    static bool _online;

    public static bool IsOnline
    {
        get { lock (Gate) return _online; }
        set { lock (Gate) _online = value; }
    }

    /// Why a request to `url` isn't sent right now; null when it may go.
    public static string? BlockReason(Uri url) => string.IsNullOrEmpty(url.Host) ? null : BlockReason(url.Host);

    /// Why `host` can't be reached right now; null when it may.
    // The mode switched off in Settings → Features: Postix works online.
    public static string? BlockReason(string host) => IsOnline || !Feature.IsOn(Feature.NetworkMode) || IsLocal(host) ? null : Message(host);

    public static string Message(string host) =>
        $"Postix is Offline, so it doesn't send requests to {host}. Switch to Online (top right) to send it.";

    /// Raised whenever something was not sent because of Offline (the app pulses the switch).
    public static event Action? OnBlocked;
    public static void Blocked() => OnBlocked?.Invoke();

    /// The marker the UI looks for to tell an Offline block from a real failure.
    public const string Marker = "Postix is Offline";
    public static bool IsOfflineBlock(string? error) => error?.StartsWith(Marker, StringComparison.Ordinal) == true;

    /// This PC or the local network: allowed even Offline.
    public static bool IsLocal(string rawHost)
    {
        var h = rawHost.Trim().ToLowerInvariant();
        if (h.StartsWith('[') && h.EndsWith(']')) h = h[1..^1];
        if (h.EndsWith('.')) h = h[..^1];
        if (h.Length == 0) return true;
        if (h == "localhost" || h.EndsWith(".localhost") || h.EndsWith(".local")) return true;
        if (Ipv4(h) is { } v4)
        {
            int a = v4[0], b = v4[1];
            return a == 127 || a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) || (a == 169 && b == 254)
                || (a == 0 && b == 0 && v4[2] == 0 && v4[3] == 0);
        }
        if (h.Contains(':'))
        {
            var zone = h.IndexOf('%');
            if (zone >= 0) h = h[..zone];
            if (!IPAddress.TryParse(h, out var ip) || ip.AddressFamily != AddressFamily.InterNetworkV6) return false;
            var x = ip.GetAddressBytes();
            if (x.All(v => v == 0)) return true;                                           // ::
            if (x.Take(15).All(v => v == 0) && x[15] == 1) return true;                    // ::1
            if ((x[0] & 0xFE) == 0xFC) return true;                                        // fc00::/7
            if (x[0] == 0xFE && (x[1] & 0xC0) == 0x80) return true;                        // fe80::/10
            if (x.Take(10).All(v => v == 0) && x[10] == 0xFF && x[11] == 0xFF)             // ::ffff:a.b.c.d
                return IsLocal($"{x[12]}.{x[13]}.{x[14]}.{x[15]}");
            return false;
        }
        // A single-label name ("nas", "printer"): the local network.
        return !h.Contains('.');
    }

    static int[]? Ipv4(string h)
    {
        var p = h.Split('.');
        if (p.Length != 4) return null;
        var n = new int[4];
        for (var i = 0; i < 4; i++)
        {
            if (p[i].Length == 0 || !p[i].All(char.IsAsciiDigit) || !int.TryParse(p[i], out n[i]) || n[i] > 255) return null;
        }
        return n;
    }

    // Network check

    /// Replaced in tests: whether the internet can be reached. The real one never runs in selftest.
    public static Func<Task<bool>> Probe = RealProbe;

    /// Asked by the user ("Check network"), so it runs in Offline mode too.
    public static Task<bool> CheckNetwork() => Probe();

    static async Task<bool> RealProbe()
    {
        if (!NetworkInterface.GetIsNetworkAvailable()) return false;
        try
        {
            using var h = new HttpClientHandler { UseProxy = true, UseCookies = false, Credentials = null, UseDefaultCredentials = false };
            using var c = new HttpClient(h) { Timeout = TimeSpan.FromSeconds(5) };
            using var r = await c.SendAsync(new HttpRequestMessage(HttpMethod.Head, "https://captive.apple.com/hotspot-detect.html"));
            var s = (int)r.StatusCode;
            return s >= 200 && s < 400;
        }
        catch { return false; }
    }
}
