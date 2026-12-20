using System.Net;
using System.Net.Sockets;
using System.Text;

namespace Postix.Core;

/// The authorization code grant: opens the browser, catches the redirect on a loopback port (RFC 8252), swaps the code for a token.
public static class OAuthBrowser
{
    /// Opens a URL in the browser; tests replace it.
    public static Func<Uri, bool> Open { get; set; } = u =>
    {
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(u.AbsoluteUri) { UseShellExecute = true }); return true; }
        catch (Exception e) { Log.Error("oauth", "Could not open the browser: " + e.GetType().Name); return false; }
    };
    public static TimeSpan Timeout { get; set; } = TimeSpan.FromMinutes(5);

    /// The loopback port of a callback like http://127.0.0.1:53682/callback; null when it isn't a loopback http address.
    public static int? LoopbackPort(string callback) =>
        Uri.TryCreate(callback, UriKind.Absolute, out var u) && u.Scheme == Uri.UriSchemeHttp && (u.Host is "127.0.0.1" or "localhost" or "[::1]") ? u.Port : null;

    /// Gets a token with the browser. `askRedirect` is used when the callback isn't a loopback address: the person pastes the URL they were sent to.
    public static async Task<OAuthToken> SignIn(Auth a, OAuthTokenStore store, bool verifySsl, Func<Task<string?>>? askRedirect, CancellationToken cancel)
    {
        var state = OAuth2.Base64Url(System.Security.Cryptography.RandomNumberGenerator.GetBytes(16));
        var verifier = a.OAuthPkce ? OAuth2.MakeVerifier() : null;
        var url = OAuth2.AuthorizationUrl(a, state, verifier);
        // Offline: no browser sign-in to a non-local server (checked before the browser opens).
        if (NetworkMode.BlockReason(url) is { } offline) { NetworkMode.Blocked(); throw new OAuthException(offline); }
        string redirect;
        if (LoopbackPort(a.OAuthCallbackUrl) is int port)
        {
            using var catcher = new LoopbackCatcher(port);
            if (!Open(url)) throw new OAuthException("OAuth 2.0: could not open the browser");
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel);
            timeout.CancelAfter(Timeout);
            try { redirect = await catcher.Wait(timeout.Token); }
            catch (OperationCanceledException) when (!cancel.IsCancellationRequested) { throw new OAuthException("OAuth 2.0: no answer from the browser in 5 minutes"); }
        }
        else
        {
            if (!Open(url)) throw new OAuthException("OAuth 2.0: could not open the browser");
            redirect = (askRedirect == null ? null : await askRedirect()) ?? throw new OperationCanceledException();
        }
        var code = OAuth2.CodeFromCallback(redirect, state);
        return await OAuth2.Fetch(a, store, verifySsl, cancel, code: code, verifier: verifier);
    }
}

/// Listens on 127.0.0.1:port for one browser redirect and answers it with a short "done" page.
public sealed class LoopbackCatcher : IDisposable
{
    readonly TcpListener listener;
    readonly int port;

    public LoopbackCatcher(int port)
    {
        this.port = port;
        listener = new TcpListener(IPAddress.Loopback, port);
        try { listener.Start(); }
        catch (SocketException) { throw new OAuthException($"OAuth 2.0: port {port} is busy. Change the Callback URL's port."); }
    }

    /// The full redirect URL (http://127.0.0.1:port/path?code=…&state=…).
    public async Task<string> Wait(CancellationToken cancel)
    {
        while (true)
        {
            using var client = await listener.AcceptTcpClientAsync(cancel);
            using var stream = client.GetStream();
            var buf = new byte[8192]; var got = 0;
            using (var read = CancellationTokenSource.CreateLinkedTokenSource(cancel))
            {
                read.CancelAfter(5000);
                try
                {
                    while (got < buf.Length)
                    {
                        var n = await stream.ReadAsync(buf.AsMemory(got), read.Token);
                        if (n == 0) break;
                        got += n;
                        if (Encoding.ASCII.GetString(buf, 0, got).Contains("\r\n")) break;
                    }
                }
                catch (OperationCanceledException) when (!cancel.IsCancellationRequested) { continue; }
            }
            var first = Encoding.ASCII.GetString(buf, 0, got).Split("\r\n")[0].Split(' ');
            if (first.Length < 2 || first[0] != "GET" || !first[1].StartsWith('/')) { await Reply(stream, 400, "Bad request"); continue; }
            if (first[1].StartsWith("/favicon")) { await Reply(stream, 404, ""); continue; }
            var target = first[1];
            var hasAnswer = target.Contains("code=") || target.Contains("error=");
            await Reply(stream, 200, hasAnswer
                ? "<!doctype html><meta charset=utf-8><title>Postix</title><body style=\"font:16px system-ui;text-align:center;padding-top:80px\"><h2>Done</h2><p>You can close this tab and go back to Postix.</p>"
                : "<!doctype html><meta charset=utf-8><title>Postix</title><body style=\"font:16px system-ui;text-align:center;padding-top:80px\"><p>Waiting for the sign-in…</p>");
            if (hasAnswer) return $"http://127.0.0.1:{port}{target}";
        }
    }

    static async Task Reply(NetworkStream s, int status, string html)
    {
        var body = Encoding.UTF8.GetBytes(html);
        var head = Encoding.ASCII.GetBytes($"HTTP/1.1 {status} {(status == 200 ? "OK" : "Error")}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {body.Length}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n");
        try { await s.WriteAsync(head); await s.WriteAsync(body); await s.FlushAsync(); } catch { }
    }

    public void Dispose() { try { listener.Stop(); } catch { } }
}
