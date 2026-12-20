using System.Diagnostics;
using System.Net;
using System.Net.Sockets;

namespace Postix.Core;

public static partial class SelfTest
{
    /// Postix with no internet: local servers still answer, and a failed request says why
    /// (offline, no such host, nothing listening) instead of a bare socket message.
    static async Task OfflineTests()
    {
        var u = new Uri("http://api.test:8080/x");
        Check(Http.Explain(new HttpRequestException("x", new SocketException((int)SocketError.NetworkUnreachable)), u).StartsWith("No internet connection"), "offline: says there is no internet");
        Check(Http.Explain(new HttpRequestException("x", new SocketException((int)SocketError.HostNotFound)), u) == "Could not find host \"api.test\". Check the address, or your internet connection.", "offline: unknown host explained");
        Check(Http.Explain(new HttpRequestException("x", new SocketException((int)SocketError.ConnectionRefused)), u).StartsWith("Could not connect to api.test:8080"), "offline: nothing listening explained");

        // A port nobody listens on: fails at once with a clear reason
        var l = new TcpListener(IPAddress.Loopback, 0); l.Start(); var port = ((IPEndPoint)l.LocalEndpoint).Port; l.Stop();
        var sw = Stopwatch.StartNew();
        string r;
        try { await Http.Send(new ResolvedRequest { Method = "GET", Url = new Uri($"http://127.0.0.1:{port}/"), TimeoutMs = 20_000 }, default); r = "sent"; }
        catch (Exception e) { r = e.Message; }
        Check(r.StartsWith($"Could not connect to 127.0.0.1:{port}") && sw.Elapsed.TotalSeconds < 3, $"offline: a closed local port fails at once ({sw.Elapsed.TotalSeconds:0.00} s): {r}");

        // .invalid never resolves (RFC 6761): the answer comes back quickly with or without internet
        sw.Restart();
        try { await Http.Send(new ResolvedRequest { Method = "GET", Url = new Uri("http://postix-offline-check.invalid/"), TimeoutMs = 20_000 }, default); r = "sent"; }
        catch (Exception e) { r = e.Message; }
        Check(r.StartsWith("Could not find host \"postix-offline-check.invalid\"") && sw.Elapsed.TotalSeconds < 10, "offline: unknown host fails fast: " + r);
    }
}
