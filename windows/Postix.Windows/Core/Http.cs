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

    static readonly HttpClient Strict = MakeClient(true), Lenient = MakeClient(false);

    static HttpClient MakeClient(bool verify)
    {
        var h = new SocketsHttpHandler
        {
            AllowAutoRedirect = false,      // done by hand: credentials are dropped when a redirect leaves the site
            UseCookies = false,
            AutomaticDecompression = DecompressionMethods.All,
            PooledConnectionLifetime = TimeSpan.FromMinutes(5),
            MaxConnectionsPerServer = 64,
        };
        if (!verify) h.SslOptions.RemoteCertificateValidationCallback = (_, _, _, _) => true;
        return new HttpClient(h) { Timeout = Timeout.InfiniteTimeSpan };
    }

    /// Same scheme, host and port: credentials may follow a redirect.
    public static bool SameOrigin(Uri a, Uri b) =>
        a.Scheme.Equals(b.Scheme, StringComparison.OrdinalIgnoreCase) && a.Host.Equals(b.Host, StringComparison.OrdinalIgnoreCase) && a.Port == b.Port;

    static readonly string[] Credentials = { "Authorization", "Cookie", "Proxy-Authorization" };

    public static async Task<HttpResult> Send(ResolvedRequest req, CancellationToken cancel)
    {
        if (req.Url.Scheme != Uri.UriSchemeHttp && req.Url.Scheme != Uri.UriSchemeHttps) throw new SendException("Only http:// and https:// URLs can be sent");
        var client = req.VerifySsl ? Strict : Lenient;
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
            throw new SendException(e.InnerException?.Message ?? e.Message);
        }
    }

    public static string Reason(int code) => code switch
    {
        200 => "OK", 201 => "Created", 202 => "Accepted", 204 => "No Content", 301 => "Moved Permanently", 302 => "Found",
        303 => "See Other", 304 => "Not Modified", 307 => "Temporary Redirect", 308 => "Permanent Redirect", 400 => "Bad Request",
        401 => "Unauthorized", 403 => "Forbidden", 404 => "Not Found", 405 => "Method Not Allowed", 408 => "Request Timeout",
        409 => "Conflict", 413 => "Payload Too Large", 415 => "Unsupported Media Type", 422 => "Unprocessable Entity",
        429 => "Too Many Requests", 500 => "Internal Server Error", 501 => "Not Implemented", 502 => "Bad Gateway",
        503 => "Service Unavailable", 504 => "Gateway Timeout", _ => "",
    };

    public static string Bytes(long n) => n < 1024 ? $"{n} B" : n < 1024 * 1024 ? $"{n / 1024.0:0.##} KB" : $"{n / 1024.0 / 1024.0:0.##} MB";
}
