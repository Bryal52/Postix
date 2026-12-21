using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Text;

namespace Postix.Core;

public sealed class Header
{
    public string Name { get; set; } = "";
    public string Value { get; set; } = "";
    public Header() { }
    public Header(string name, string value) { Name = name; Value = value; }
}

/// A request with every {{variable}} filled, checked and ready to send.
public sealed class ResolvedRequest
{
    public string Method { get; set; } = "GET";
    public Uri Url { get; set; } = new("http://localhost");
    public List<Header> Headers { get; set; } = new();
    public byte[]? Body { get; set; }
    public bool VerifySsl { get; set; } = true;
    public bool FollowRedirects { get; set; }
    public int TimeoutMs { get; set; } = 30_000;
}

public sealed class HttpResult
{
    public int Status { get; set; }
    public string Reason { get; set; } = "";
    public List<Header> Headers { get; set; } = new();
    public byte[] Body { get; set; } = Array.Empty<byte>();
    public double DurationMs { get; set; }
    public DateTime ReceivedAt { get; set; } = DateTime.Now;

    public string? Header(string name) => Headers.FirstOrDefault(h => h.Name.Equals(name, StringComparison.OrdinalIgnoreCase))?.Value;
    [System.Text.Json.Serialization.JsonIgnore] public string Text => Encoding.UTF8.GetString(Body);
}

public sealed class SendException(string message) : Exception(message);

public static class Http
{
    /// Bodies bigger than this are stopped: an endless or huge answer would eat all memory.
    public static long MaxBodyBytes = 256L << 20;

    /// An HTTP token (method or header name): letters, digits and !#$%&'*+-.^_`|~ only.
    public static bool IsToken(string s) => s.Length > 0 && s.All(c => c < 128 && (char.IsLetterOrDigit(c) || "!#$%&'*+-.^_`|~".Contains(c)));

    public static string GraphqlBody(string query, string variables)
    {
        var v = variables.Trim();
        return "{\"query\":" + System.Text.Json.JsonSerializer.Serialize(query) + ",\"variables\":" + (v.Length == 0 ? "{}" : v) + "}";
    }

    /// Fills variables and checks the request: only http(s) (file:// would read local files and a script could forward them),
    /// methods and header names must be tokens, and no line breaks in headers (no smuggled extra headers).
    public static ResolvedRequest Resolve(RequestSpec spec, Func<string, string> fill)
    {
        var url = fill(spec.Url).Trim();
        if (!url.Contains("://")) url = "http://" + url;
        if (spec.Auth.Type == AuthType.apikey && !spec.Auth.ApiInHeader && spec.Auth.ApiKey.Length > 0)
            url += (url.Contains('?') ? "&" : "?") + Uri.EscapeDataString(fill(spec.Auth.ApiKey)) + "=" + Uri.EscapeDataString(fill(spec.Auth.ApiValue));
        var scheme = System.Text.RegularExpressions.Regex.Match(url, "^([a-zA-Z][a-zA-Z0-9+.-]*)://").Groups[1].Value.ToLowerInvariant();
        if (scheme != "http" && scheme != "https") throw new SendException($"Only http:// and https:// URLs can be sent (not {scheme}://)");
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) || string.IsNullOrEmpty(uri.Host)) throw new SendException("Invalid URL: " + url);
        if (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps)
            throw new SendException($"Only http:// and https:// URLs can be sent (not {uri.Scheme}://)");
        var method = spec.Method.Trim().ToUpperInvariant();
        if (!IsToken(method)) throw new SendException("Invalid method: " + method[..Math.Min(40, method.Length)]);

        var r = new ResolvedRequest { Method = method, Url = uri, VerifySsl = spec.Settings.VerifySsl, FollowRedirects = spec.Settings.FollowRedirects, TimeoutMs = spec.Settings.TimeoutMs ?? 30_000 };
        foreach (var h in spec.Headers.Where(h => h.Enabled && h.Key.Trim().Length > 0)) r.Headers.Add(new(fill(h.Key).Trim(), fill(h.Value)));
        bool Has(string n) => r.Headers.Any(h => h.Name.Equals(n, StringComparison.OrdinalIgnoreCase));
        switch (spec.Auth.Type)
        {
            case AuthType.bearer when !Has("Authorization"): r.Headers.Add(new("Authorization", "Bearer " + fill(spec.Auth.Token))); break;
            case AuthType.basic when !Has("Authorization"):
                r.Headers.Add(new("Authorization", "Basic " + Convert.ToBase64String(Encoding.UTF8.GetBytes(fill(spec.Auth.Username) + ":" + fill(spec.Auth.Password))))); break;
            case AuthType.apikey when spec.Auth.ApiInHeader && spec.Auth.ApiKey.Length > 0: r.Headers.Add(new(fill(spec.Auth.ApiKey).Trim(), fill(spec.Auth.ApiValue))); break;
        }

        var b = spec.Body;
        switch (b.Mode)
        {
            case BodyMode.raw:
                r.Body = Encoding.UTF8.GetBytes(fill(b.Raw));
                if (!Has("Content-Type")) r.Headers.Add(new("Content-Type", Body.ContentType(b.Language)));
                break;
            case BodyMode.urlencoded:
                r.Body = Encoding.UTF8.GetBytes(string.Join("&", b.Urlencoded.Where(f => f.Enabled && f.Key.Length > 0)
                    .Select(f => Uri.EscapeDataString(fill(f.Key)) + "=" + Uri.EscapeDataString(fill(f.Value)))));
                if (!Has("Content-Type")) r.Headers.Add(new("Content-Type", "application/x-www-form-urlencoded"));
                break;
            case BodyMode.formdata:
                {
                    var boundary = "----PostixBoundary" + Guid.NewGuid().ToString("N")[..16];
                    using var ms = new MemoryStream();
                    void W(string s) { var x = Encoding.UTF8.GetBytes(s); ms.Write(x); }
                    foreach (var f in b.Form.Where(f => f.Enabled && f.Key.Length > 0))
                    {
                        W($"--{boundary}\r\n");
                        if (f.IsFile)
                        {
                            var path = Environment.ExpandEnvironmentVariables(fill(f.Value));
                            if (!File.Exists(path)) throw new SendException("Could not read file " + f.Value);
                            W($"Content-Disposition: form-data; name=\"{Esc(fill(f.Key))}\"; filename=\"{Esc(Path.GetFileName(path))}\"\r\nContent-Type: application/octet-stream\r\n\r\n");
                            ms.Write(File.ReadAllBytes(path));
                            W("\r\n");
                        }
                        else W($"Content-Disposition: form-data; name=\"{Esc(fill(f.Key))}\"\r\n\r\n{fill(f.Value)}\r\n");
                    }
                    W($"--{boundary}--\r\n");
                    r.Body = ms.ToArray();
                    r.Headers.RemoveAll(h => h.Name.Equals("Content-Type", StringComparison.OrdinalIgnoreCase));
                    r.Headers.Add(new("Content-Type", "multipart/form-data; boundary=" + boundary));
                    break;
                }
            case BodyMode.binary:
                {
                    if (b.BinaryPath.Length == 0) break;
                    var path = Environment.ExpandEnvironmentVariables(fill(b.BinaryPath));
                    if (!File.Exists(path)) throw new SendException("Could not read file " + b.BinaryPath);
                    r.Body = File.ReadAllBytes(path);
                    if (!Has("Content-Type")) r.Headers.Add(new("Content-Type", "application/octet-stream"));
                    break;
                }
            case BodyMode.graphql:
                r.Body = Encoding.UTF8.GetBytes(GraphqlBody(fill(b.GraphqlQuery), fill(b.GraphqlVariables)));
                if (!Has("Content-Type")) r.Headers.Add(new("Content-Type", "application/json"));
                break;
        }
        var bad = r.Headers.FirstOrDefault(h => !IsToken(h.Name) || h.Value.Contains('\r') || h.Value.Contains('\n'));
        if (bad != null) throw new SendException($"Invalid header \"{bad.Name[..Math.Min(40, bad.Name.Length)]}\": names are letters, digits and -, values can't contain line breaks");
        return r;
        static string Esc(string s) => s.Replace("\"", "%22").Replace("\r", "").Replace("\n", "");
    }

    /// Headers a client adds by itself (shown greyed out under the user's headers, like Postman).
    public static List<Header> AutoHeaders(RequestSpec spec)
    {
        var list = new List<Header>();
        bool Has(string n) => spec.Headers.Any(h => h.Enabled && h.Key.Equals(n, StringComparison.OrdinalIgnoreCase));
        list.Add(new("Host", Uri.TryCreate(spec.Url.Contains("://") ? spec.Url : "http://" + spec.Url, UriKind.Absolute, out var u) ? u.Authority : "<calculated>"));
        if (spec.Auth.Type == AuthType.bearer && !Has("Authorization")) list.Add(new("Authorization", "Bearer <token>"));
        if (spec.Auth.Type == AuthType.basic && !Has("Authorization")) list.Add(new("Authorization", "Basic <calculated>"));
        if (spec.Auth.Type == AuthType.oauth2 && !Has("Authorization")) list.Add(new("Authorization", spec.Auth.OAuthHeaderPrefix + " <OAuth 2.0 token>"));
        if (spec.Auth.Type == AuthType.digest && !Has("Authorization")) list.Add(new("Authorization", "Digest <answers the server's challenge>"));
        if (spec.Auth.Type == AuthType.awsv4) { list.Add(new("X-Amz-Date", "<now>")); list.Add(new("Authorization", "AWS4-HMAC-SHA256 <signature>")); }
        if (spec.Auth.Type == AuthType.jwt && spec.Auth.JwtInHeader && !Has("Authorization")) list.Add(new("Authorization", (spec.Auth.JwtHeaderPrefix.Trim() + " <JWT signed on send>").Trim()));
        if (spec.Auth.Type == AuthType.ntlm && !Has("Authorization")) list.Add(new("Authorization", "NTLM <answers the server's challenge>"));
        if (spec.Body.Mode != BodyMode.none)
        {
            if (!Has("Content-Type")) list.Add(new("Content-Type", spec.Body.Mode switch
            {
                BodyMode.raw => Body.ContentType(spec.Body.Language), BodyMode.urlencoded => "application/x-www-form-urlencoded",
                BodyMode.formdata => "multipart/form-data; boundary=<calculated>", BodyMode.graphql => "application/json", _ => "application/octet-stream",
            }));
            list.Add(new("Content-Length", "<calculated>"));
        }
        if (!Has("User-Agent")) list.Add(new("User-Agent", UserAgent));
        if (!Has("Accept")) list.Add(new("Accept", "*/*"));
        list.Add(new("Accept-Encoding", "gzip, deflate, br"));
        list.Add(new("Connection", "keep-alive"));
        return list;
    }

    public static readonly string UserAgent = "Postix/" + (typeof(Http).Assembly.GetName().Version?.ToString(3) ?? "1.0.0");

    /// Clients by (verify SSL, settings generation, client certificate): rebuilt when Settings → Certificates & Proxy change.
    static readonly Dictionary<(bool, int, Guid?), HttpClient> Clients = new();
    /// Hosts that asked for a client certificate we didn't have (for a clear error).
    static NetworkConfig? clientsFor;
    static readonly HashSet<string> CertificateAsked = new(StringComparer.OrdinalIgnoreCase);

    /// Settings → Certificates & Proxy, unless switched off in Settings → Features (system defaults then).
    static NetworkConfig? Net => Feature.IsOn(Feature.CertificatesProxy) ? NetworkConfig.Shared : null;

    static HttpClient Client(bool verify, Uri url)
    {
        var net = Net;
        var gen = net?.Generation ?? 0;
        var row = net?.Certificate(url.Host, url.Port);
        var cert = url.Scheme == Uri.UriSchemeHttps && row != null ? net!.Identity(url.Host, url.Port) : null;   // throws CertificateException
        var key = (verify, gen, cert == null ? (Guid?)null : row!.Id);
        lock (Clients)
        {
            // Old clients are dropped, not disposed: a request may still be using one.
            if (!ReferenceEquals(clientsFor, net)) { Clients.Clear(); clientsFor = net; }
            if (Clients.TryGetValue(key, out var c)) return c;
            foreach (var old in Clients.Keys.Where(k => k.Item2 != gen).ToList()) Clients.Remove(old);
            c = MakeClient(verify, net, cert);
            Clients[key] = c;
            return c;
        }
    }

    /// A client of its own on ONE connection, for handshakes that authenticate the connection (NTLM).
    /// With `credentials` the system answers the challenge (Windows SSPI). Dispose it when done.
    public static HttpClient DedicatedClient(bool verify, Uri url, ICredentials? credentials = null)
    {
        var net = Net;
        var row = net?.Certificate(url.Host, url.Port);
        var cert = url.Scheme == Uri.UriSchemeHttps && row != null ? net!.Identity(url.Host, url.Port) : null;
        return MakeClient(verify, net, cert, maxConnections: 1, credentials: credentials);
    }

    static HttpClient MakeClient(bool verify, NetworkConfig? net, System.Security.Cryptography.X509Certificates.X509Certificate2? cert,
                                 int maxConnections = 64, ICredentials? credentials = null)
    {
        var h = new SocketsHttpHandler
        {
            AllowAutoRedirect = false,      // done by hand: credentials are dropped when a redirect leaves the site
            UseCookies = false,
            AutomaticDecompression = DecompressionMethods.All,
            PooledConnectionLifetime = TimeSpan.FromMinutes(5),
            MaxConnectionsPerServer = maxConnections,
            // Never a system login prompt: a login is answered only when Postix was given one.
            Credentials = credentials,
            PreAuthenticate = false,
        };
        if (!verify) h.SslOptions.RemoteCertificateValidationCallback = (_, _, _, _) => true;
        // mTLS: the certificate set up for this host, and only for it; otherwise note that the server asked.
        h.SslOptions.LocalCertificateSelectionCallback = (_, targetHost, _, _, issuers) =>
        {
            if (cert != null) return cert;
            if (issuers is { Length: > 0 }) lock (CertificateAsked) CertificateAsked.Add(targetHost);
            return null!;
        };
        if (cert != null) h.SslOptions.ClientCertificates = new System.Security.Cryptography.X509Certificates.X509CertificateCollection { cert };
        switch (net?.Settings.Proxy.Mode)
        {
            case ProxyMode.none: h.UseProxy = false; break;
            case ProxyMode.custom when net.Proxy() is { } proxy: h.UseProxy = true; h.Proxy = proxy; break;
        }
        return new HttpClient(h) { Timeout = Timeout.InfiniteTimeSpan };
    }

    /// Same scheme, host and port: credentials may follow a redirect.
    public static bool SameOrigin(Uri a, Uri b) =>
        a.Scheme.Equals(b.Scheme, StringComparison.OrdinalIgnoreCase) && a.Host.Equals(b.Host, StringComparison.OrdinalIgnoreCase) && a.Port == b.Port;

    static readonly string[] Credentials = { "Authorization", "Cookie", "Proxy-Authorization" };

    /// `via`: a client of the caller's (NTLM's single connection); redirects then stay on it.
    public static async Task<HttpResult> Send(ResolvedRequest req, CancellationToken cancel, HttpClient? via = null)
    {
        if (req.Url.Scheme != Uri.UriSchemeHttp && req.Url.Scheme != Uri.UriSchemeHttps) throw new SendException("Only http:// and https:// URLs can be sent");
        if (NetworkMode.BlockReason(req.Url) is { } blocked) { NetworkMode.Blocked(); throw new SendException(blocked); }
        HttpClient client;
        try { client = via ?? Client(req.VerifySsl, req.Url); }
        catch (CertificateException e) { throw new SendException(e.Message); }
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        timeout.CancelAfter(req.TimeoutMs);
        var sw = Stopwatch.StartNew();
        var url = req.Url;
        var method = req.Method;
        var headers = req.Headers.ToList();
        var body = req.Body;
        try
        {
            for (int hop = 0; ; hop++)
            {
                // Offline: a redirect to a non-local host doesn't leave either (the first hop is checked above).
                if (hop > 0 && NetworkMode.BlockReason(url) is { } offline) { NetworkMode.Blocked(); throw new SendException(offline); }
                if (hop > 0 && via == null) { try { client = Client(req.VerifySsl, url); } catch (CertificateException e) { throw new SendException(e.Message); } }
                using var msg = new HttpRequestMessage(new HttpMethod(method), url);
                if (body != null) msg.Content = new ByteArrayContent(body);
                foreach (var h in headers)
                {
                    if (msg.Headers.TryAddWithoutValidation(h.Name, h.Value)) continue;
                    msg.Content ??= new ByteArrayContent(Array.Empty<byte>());
                    msg.Content.Headers.Remove(h.Name);
                    msg.Content.Headers.TryAddWithoutValidation(h.Name, h.Value);
                }
                if (!headers.Any(h => h.Name.Equals("User-Agent", StringComparison.OrdinalIgnoreCase))) msg.Headers.TryAddWithoutValidation("User-Agent", UserAgent);
                if (!headers.Any(h => h.Name.Equals("Accept", StringComparison.OrdinalIgnoreCase))) msg.Headers.TryAddWithoutValidation("Accept", "*/*");

                using var resp = await client.SendAsync(msg, HttpCompletionOption.ResponseHeadersRead, timeout.Token);
                var code = (int)resp.StatusCode;
                if (code == 407 && Net is { } net && net.ViaCustomProxy(url))
                {
                    var user = net.Settings.Proxy.Username;
                    throw new SendException(user.Length == 0
                        ? "The proxy asks for a login (407). Add a username and password in Settings → Certificates & Proxy."
                        : $"The proxy did not accept the login for \"{user}\" (407). Check it in Settings → Certificates & Proxy.");
                }
                if (req.FollowRedirects && code is 301 or 302 or 303 or 307 or 308 && resp.Headers.Location != null && hop < 10)
                {
                    var next = resp.Headers.Location.IsAbsoluteUri ? resp.Headers.Location : new Uri(url, resp.Headers.Location);
                    if (next.Scheme != Uri.UriSchemeHttp && next.Scheme != Uri.UriSchemeHttps) throw new SendException("Redirect to a non-http URL refused");
                    if (!SameOrigin(url, next)) headers.RemoveAll(h => Credentials.Any(c => c.Equals(h.Name, StringComparison.OrdinalIgnoreCase)));
                    if (code == 303 || (code is 301 or 302 && method == "POST"))
                    {
                        method = "GET"; body = null;
                        headers.RemoveAll(h => h.Name.Equals("Content-Type", StringComparison.OrdinalIgnoreCase) || h.Name.Equals("Content-Length", StringComparison.OrdinalIgnoreCase));
                    }
                    url = next;
                    continue;
                }

                if (resp.Content.Headers.ContentLength is long len && len > MaxBodyBytes)
                    throw new SendException($"Response is bigger than {MaxBodyBytes >> 20} MB, stopped");
                using var stream = await resp.Content.ReadAsStreamAsync(timeout.Token);
                using var ms = new MemoryStream();
                var buf = new byte[81920];
                int n;
                while ((n = await stream.ReadAsync(buf, timeout.Token)) > 0)
                {
                    if (ms.Length + n > MaxBodyBytes) throw new SendException($"Response is bigger than {MaxBodyBytes >> 20} MB, stopped");
                    ms.Write(buf, 0, n);
                }
                var result = new HttpResult
                {
                    Status = code,
                    Reason = resp.ReasonPhrase ?? "",
                    Body = ms.ToArray(),
                    DurationMs = sw.Elapsed.TotalMilliseconds,
                    ReceivedAt = DateTime.Now,
                };
                foreach (var h in resp.Headers.Concat(resp.Content.Headers))
                    foreach (var v in h.Value) result.Headers.Add(new(h.Key, v));
                result.Headers.Sort((a, b) => string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase));
                return result;
            }
        }
        catch (OperationCanceledException) when (!cancel.IsCancellationRequested)
        {
            throw new SendException($"No response in {req.TimeoutMs / 1000.0:0.#} s (timeout)");
        }
        catch (HttpRequestException e)
        {
            throw new SendException(Explain(e, url));
        }
    }

    /// The server ended the TLS session during or right after the handshake (an alert, a reset) — not a failed check
    /// of the server's own certificate, which has its own message.
    static bool DroppedHandshake(Exception e)
    {
        for (Exception? x = e; x != null; x = x.InnerException)
        {
            if (x is System.Security.Authentication.AuthenticationException a && a.Message.Contains("remote certificate", StringComparison.OrdinalIgnoreCase)) return false;
            var m = x.Message;
            if (m.Contains("decryption operation failed", StringComparison.OrdinalIgnoreCase) || m.Contains("forcibly closed", StringComparison.OrdinalIgnoreCase)
                || m.Contains("connection was closed", StringComparison.OrdinalIgnoreCase) || m.Contains("handshake", StringComparison.OrdinalIgnoreCase))
                return true;
        }
        return false;
    }

    /// What went wrong, in words that say what to do: offline, no such host, nothing listening.
    public static string Explain(HttpRequestException e, Uri url)
    {
        var target = url.IsDefaultPort ? url.Host : $"{url.Host}:{url.Port}";
        var socket = e.InnerException as System.Net.Sockets.SocketException ?? e.InnerException?.InnerException as System.Net.Sockets.SocketException;
        if (Net is { } net && net.ViaCustomProxy(url))
        {
            var p = net.Settings.Proxy;
            var proxy = $"{p.Host.Trim()}:{p.Port}";
            if (socket?.SocketErrorCode is System.Net.Sockets.SocketError.ConnectionRefused or System.Net.Sockets.SocketError.HostNotFound or System.Net.Sockets.SocketError.TimedOut
                || e.HttpRequestError == HttpRequestError.ProxyTunnelError)
                return $"Could not reach the proxy {proxy}, or it refused the connection. Is it running? Change it in Settings → Certificates & Proxy.";
        }
        // The server asked for a client certificate we don't have, then dropped the connection. Windows reports that as
        // a reset ("forcibly closed") rather than a TLS error, so any failure after the ask counts.
        if (url.Scheme == Uri.UriSchemeHttps)
        {
            bool asked; lock (CertificateAsked) asked = CertificateAsked.Contains(url.Host);
            if (asked && Net?.Certificate(url.Host, url.Port) == null)
                return $"{target} asks for a client certificate. Add one for this host in Settings → Certificates & Proxy.";
            // Not every server lists the certificates it accepts, so the ask may go unnoticed: a handshake the server
            // broke off (not a problem with the server's own certificate) most often means it wanted one.
            if (Net?.Certificate(url.Host, url.Port) == null && DroppedHandshake(e))
                return $"The TLS connection to {target} was closed by the server. If it wants a client certificate, add one for this host in Settings → Certificates & Proxy.";
        }
        switch (socket?.SocketErrorCode)
        {
            case System.Net.Sockets.SocketError.NetworkDown or System.Net.Sockets.SocketError.NetworkUnreachable:
                return "No internet connection. Requests to localhost and your local network still work.";
            case System.Net.Sockets.SocketError.HostNotFound or System.Net.Sockets.SocketError.NoData or System.Net.Sockets.SocketError.TryAgain:
                return $"Could not find host \"{url.Host}\". Check the address, or your internet connection.";
            case System.Net.Sockets.SocketError.ConnectionRefused:
                return $"Could not connect to {target}: nothing answered there. Is the server running?";
            case System.Net.Sockets.SocketError.HostUnreachable:
                return $"Could not reach {target}. Check your network connection.";
        }
        if (e.HttpRequestError == HttpRequestError.NameResolutionError)
            return $"Could not find host \"{url.Host}\". Check the address, or your internet connection.";
        return e.InnerException?.Message ?? e.Message;
    }

    public static string Reason(int code) => code switch
    {
        200 => "OK", 201 => "Created", 202 => "Accepted", 204 => "No Content", 301 => "Moved Permanently", 302 => "Found",
        303 => "See Other", 304 => "Not Modified", 307 => "Temporary Redirect", 308 => "Permanent Redirect", 400 => "Bad Request",
        401 => "Unauthorized", 403 => "Forbidden", 404 => "Not Found", 405 => "Method Not Allowed", 408 => "Request Timeout",
        409 => "Conflict", 413 => "Payload Too Large", 415 => "Unsupported Media Type", 421 => "Misdirected Request", 422 => "Unprocessable Entity",
        429 => "Too Many Requests", 500 => "Internal Server Error", 501 => "Not Implemented", 502 => "Bad Gateway",
        503 => "Service Unavailable", 504 => "Gateway Timeout", _ => "",
    };

    public static string Bytes(long n) => n < 1024 ? $"{n} B" : n < 1024 * 1024 ? $"{n / 1024.0:0.##} KB" : $"{n / 1024.0 / 1024.0:0.##} MB";
}
