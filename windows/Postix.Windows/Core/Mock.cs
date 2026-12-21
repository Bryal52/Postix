using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;

namespace Postix.Core;

/// Picks the saved example that answers a request to the mock server (the same rules as Postman's mock server):
/// method and path must match, the host and {{baseUrl}} in front are ignored; a {{var}} or :param segment matches
/// any value; more literal segments win, then the best query match; header x-mock-response-name picks by name;
/// no match → 404 JSON listing the routes.
public sealed class MockMatcher
{
    public sealed class Route
    {
        public string RequestName { get; init; } = "";
        public ResponseExample Example { get; init; } = new();
        public string Method { get; init; } = "GET";
        /// Path segments; null = matches any segment.
        public List<string?> Segments { get; init; } = new();
        public List<(string key, string? value)> Query { get; init; } = new();
        public string PathText { get; init; } = "";
    }

    public sealed class Reply
    {
        public int Status { get; init; }
        public List<Header> Headers { get; init; } = new();
        public byte[] Body { get; init; } = Array.Empty<byte>();
        /// The example used; null for "no match".
        public string? ExampleName { get; init; }
    }

    public List<Route> Routes { get; }

    public MockMatcher(RequestCollection c)
    {
        Routes = c.AllExamples().Select(p =>
        {
            var (r, e) = p;
            var url = e.Request.Url.Length == 0 ? r.Spec?.Url ?? "" : e.Request.Url;
            var (segs, query) = Template(url);
            var raw = RawSegments(url);
            return new Route
            {
                RequestName = r.Name, Example = e,
                Method = (e.Request.Method.Length == 0 ? r.Spec?.Method ?? "GET" : e.Request.Method).ToUpperInvariant(),
                Segments = segs, Query = query,
                PathText = "/" + string.Join("/", segs.Select((s, i) => s ?? (i < raw.Count ? raw[i] : "*"))),
            };
        }).ToList();
    }

    public Reply Match(string method, string target, List<Header> headers)
    {
        var (path, query) = Split(target);
        var segs = path.Split('/', StringSplitOptions.RemoveEmptyEntries).Select(Decode).ToList();
        var m = method.ToUpperInvariant();
        var fits = Routes.Where(r => (r.Method == m || (m == "HEAD" && r.Method == "GET")) && r.Segments.Count == segs.Count
            && r.Segments.Zip(segs).All(p => p.First == null || p.First == p.Second)).ToList();
        var wanted = headers.FirstOrDefault(h => h.Name.Equals("x-mock-response-name", StringComparison.OrdinalIgnoreCase))?.Value.Trim();
        if (!string.IsNullOrEmpty(wanted))
        {
            var named = fits.FirstOrDefault(r => r.Example.Name.Equals(wanted, StringComparison.OrdinalIgnoreCase))
                ?? Routes.FirstOrDefault(r => r.Example.Name.Equals(wanted, StringComparison.OrdinalIgnoreCase));
            if (named != null) return Answer(named, m == "HEAD");
        }
        Route? best = null; (int, int, int) bestScore = default;
        foreach (var r in fits)   // ties: the first one
        {
            var sc = Score(r, query);
            if (best == null || sc.CompareTo(bestScore) > 0) { best = r; bestScore = sc; }
        }
        if (best != null) return Answer(best, m == "HEAD");
        return NotFound(m, "/" + string.Join("/", segs));
    }

    static (int, int, int) Score(Route r, Dictionary<string, string> query)
    {
        var literal = r.Segments.Count(s => s != null);
        int hits = 0, misses = 0;
        foreach (var (k, v) in r.Query)
        {
            if (query.TryGetValue(k, out var got)) { if (v == null || v == got) hits++; else misses++; }
            else misses++;
        }
        return (literal, hits, -misses);
    }

    static readonly HashSet<string> Skip = new(StringComparer.OrdinalIgnoreCase) { "content-length", "transfer-encoding", "connection", "content-encoding", "keep-alive" };

    static Reply Answer(Route r, bool head)
    {
        var body = r.Example.BodyData;
        var hs = r.Example.Headers.Where(h => !Skip.Contains(h.Name)).Select(h => new Header(h.Name, h.Value)).ToList();
        hs.Add(new("Content-Length", body.Length.ToString()));
        return new Reply { Status = r.Example.Status, Headers = hs, Body = head ? Array.Empty<byte>() : body, ExampleName = r.Example.Name };
    }

    static readonly JsonSerializerOptions Pretty = new() { WriteIndented = true, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    Reply NotFound(string method, string path)
    {
        var list = Routes.Select(r => $"{r.Method} {r.PathText} → {r.Example.Status} ({r.Example.Name})").ToList();
        var obj = new SortedDictionary<string, object>(StringComparer.Ordinal)
        {
            ["error"] = $"No example matches {method} {path}",
            ["hint"] = list.Count == 0
                ? "This collection has no saved examples. Send a request, then use “Save as Example” on its response."
                : "Add an example for this route, or call one of the routes below. Header x-mock-response-name picks an example by name.",
            ["routes"] = list,
        };
        var body = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(obj, Pretty));
        return new Reply { Status = 404, Headers = { new("Content-Type", "application/json; charset=utf-8"), new("Content-Length", body.Length.ToString()) }, Body = body };
    }

    // MARK: Parsing saved URLs

    /// Path segments of a saved URL with the host part removed; variables become wildcards.
    public static (List<string?>, List<(string, string?)>) Template(string url)
    {
        var segs = RawSegments(url).Select(s => s.StartsWith(':') || s.Contains("{{") ? null : Decode(s)).ToList();
        var q = url.Split('#', 2)[0];
        var query = new List<(string, string?)>();
        var i = q.IndexOf('?');
        if (i >= 0)
            foreach (var pair in q[(i + 1)..].Split('&', StringSplitOptions.RemoveEmptyEntries))
            {
                var kv = pair.Split('=', 2);
                var v = kv.Length > 1 ? kv[1] : "";
                query.Add((Decode(kv[0]), v.Contains("{{") ? null : Decode(v)));
            }
        return (segs, query);
    }

    public static List<string> RawSegments(string url)
    {
        var s = url.Trim();
        var cut = s.IndexOfAny(new[] { '?', '#' });
        if (cut >= 0) s = s[..cut];
        var scheme = s.IndexOf("://", StringComparison.Ordinal);
        if (scheme >= 0) { s = s[(scheme + 3)..]; var sl = s.IndexOf('/'); s = sl >= 0 ? s[sl..] : ""; }
        else if (!s.StartsWith('/')) { var sl = s.IndexOf('/'); s = sl >= 0 ? s[sl..] : ""; }   // host or {{baseUrl}} in front
        return s.Split('/', StringSplitOptions.RemoveEmptyEntries).ToList();
    }

    static (string, Dictionary<string, string>) Split(string target)
    {
        var t = target;
        var scheme = t.IndexOf("://", StringComparison.Ordinal);
        if (scheme >= 0) { t = t[(scheme + 3)..]; var sl = t.IndexOf('/'); t = sl >= 0 ? t[sl..] : "/"; }
        var parts = t.Split('?', 2);
        var q = new Dictionary<string, string>();
        if (parts.Length > 1)
            foreach (var pair in parts[1].Split('&', StringSplitOptions.RemoveEmptyEntries))
            {
                var kv = pair.Split('=', 2);
                q[Decode(kv[0])] = kv.Length > 1 ? Decode(kv[1]) : "";
            }
        return (parts[0], q);
    }

    static string Decode(string s) { try { return Uri.UnescapeDataString(s.Replace('+', ' ')); } catch { return s; } }
}

/// One request the mock server answered.
public sealed record MockHit(DateTime Date, string Method, string Path, int Status, string? Example, double DurationMs);

public sealed class MockServerException(string message) : Exception(message);

/// A small HTTP/1.1 server on 127.0.0.1 that answers with saved examples. Keep-alive is supported.
/// Only this computer can reach it.
public sealed class MockServer : IDisposable
{
    public int Port { get; private set; }
    public string Url => $"http://127.0.0.1:{Port}";
    /// Called on a pool thread for every answered request.
    public event Action<MockHit>? Hit;
    public bool IsRunning => listener != null;

    TcpListener? listener;
    CancellationTokenSource? stop;
    volatile MockMatcher matcher;
    readonly List<TcpClient> clients = new();

    /// The Host header names this machine: 127.0.0.1, localhost or [::1], with any port. No header (HTTP/1.0) passes.
    public static bool LocalHost(string? host)
    {
        if (host == null) return true;
        var h = host.Trim().ToLowerInvariant();
        if (h.Length == 0) return false;
        if (h.StartsWith('[')) { var close = h.IndexOf(']'); h = close > 0 ? h[1..close] : h[1..]; }
        else if (h.LastIndexOf(':') is var colon and > 0) h = h[..colon];
        return h is "127.0.0.1" or "localhost" or "::1";
    }

    const int MaxHead = 64 * 1024;
    const int MaxBody = 16 * 1024 * 1024;

    public MockServer(RequestCollection c) { matcher = new MockMatcher(c); }

    /// New examples are served right away.
    public void Update(RequestCollection c) => matcher = new MockMatcher(c);

    /// The first port from `from` that nothing listens on (127.0.0.1).
    public static int FreePort(int from = 4010)
    {
        for (int p = from; p < from + 500; p++) if (IsFree(p)) return p;
        return 0;
    }

    public static bool IsFree(int port)
    {
        try
        {
            using var s = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
            ReuseAddressOnly(s);   // TIME_WAIT leftovers don't make a port busy (the listener reuses the address too)
            s.Bind(new IPEndPoint(IPAddress.Loopback, port));
            return true;
        }
        catch { return false; }
    }

    /// SO_REUSEADDR alone (Unix): .NET's ReuseAddress also sets SO_REUSEPORT, which would let two servers share a port.
    /// Windows needs nothing: a port with only TIME_WAIT connections can be listened on again.
    static void ReuseAddressOnly(Socket s)
    {
        if (OperatingSystem.IsMacOS()) s.SetRawSocketOption(0xFFFF, 0x0004, BitConverter.GetBytes(1));
        else if (OperatingSystem.IsLinux()) s.SetRawSocketOption(1, 2, BitConverter.GetBytes(1));
    }

    public void Start(int port)
    {
        if (port is < 1 or > 65535) throw new MockServerException("The mock server could not start: port must be 1–65535");
        if (!IsFree(port)) throw new MockServerException($"Port {port} is already in use. Pick another one.");
        var l = new TcpListener(IPAddress.Loopback, port);
        ReuseAddressOnly(l.Server);
        try { l.Start(); } catch (Exception e) { throw new MockServerException("The mock server could not start: " + e.Message); }
        listener = l; Port = port;
        stop = new CancellationTokenSource();
        var token = stop.Token;
        _ = Task.Run(() => AcceptLoop(l, token));
        Log.Info("mock", $"Mock server listening on 127.0.0.1:{port}");
    }

    public void Stop()
    {
        if (listener is not { } l) return;
        listener = null;
        stop?.Cancel();
        try { l.Stop(); } catch { }
        lock (clients) { foreach (var c in clients) try { c.Close(); } catch { } clients.Clear(); }
        Log.Info("mock", $"Mock server on port {Port} stopped");
    }

    public void Dispose() => Stop();

    async Task AcceptLoop(TcpListener l, CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            TcpClient c;
            try { c = await l.AcceptTcpClientAsync(token); } catch { return; }
            lock (clients) clients.Add(c);
            _ = Task.Run(async () =>
            {
                try { await Serve(c, token); } catch { }
                finally { lock (clients) clients.Remove(c); try { c.Close(); } catch { } }
            });
        }
    }

    static int IndexOf(List<byte> buf, byte[] what)
    {
        for (int i = 0; i + what.Length <= buf.Count; i++)
        {
            int k = 0;
            while (k < what.Length && buf[i + k] == what[k]) k++;
            if (k == what.Length) return i;
        }
        return -1;
    }

    static readonly byte[] HeadEnd = "\r\n\r\n"u8.ToArray();

    async Task Serve(TcpClient c, CancellationToken token)
    {
        var s = c.GetStream();
        var buf = new List<byte>();
        var chunk = new byte[64 * 1024];
        while (!token.IsCancellationRequested)
        {
            // Answer every complete request in the buffer, then read more
            while (true)
            {
                var end = IndexOf(buf, HeadEnd);
                if (end < 0)
                {
                    if (buf.Count > MaxHead) { await Send(s, Plain(431, "Request header too large")); return; }
                    break;
                }
                var head = Encoding.UTF8.GetString(buf.GetRange(0, end).ToArray());
                var lines = head.Split("\r\n");
                var start = lines[0].Split(' ');
                if (start.Length < 3) { await Send(s, Plain(400, "Bad request line")); return; }
                string method = start[0], target = start[1], version = start[2];
                var headers = new List<Header>();
                foreach (var l in lines.Skip(1))
                {
                    var i = l.IndexOf(':');
                    if (i > 0) headers.Add(new(l[..i].Trim(), l[(i + 1)..].Trim()));
                }
                string? Value(string n) => headers.FirstOrDefault(h => h.Name.Equals(n, StringComparison.OrdinalIgnoreCase))?.Value;
                // DNS rebinding: a web page can point its own name at 127.0.0.1 and read the examples. Only local names pass.
                if (!LocalHost(Value("Host"))) { await Send(s, Plain(421, "This mock server answers only requests to 127.0.0.1, localhost or [::1]")); return; }
                if (Value("Transfer-Encoding")?.ToLowerInvariant().Contains("chunked") == true)
                { await Send(s, Plain(411, "Chunked request bodies are not supported; send Content-Length")); return; }
                var length = int.TryParse(Value("Content-Length") ?? "0", out var n) ? n : -1;
                if (length < 0 || length > MaxBody) { await Send(s, Plain(413, "Request body too large")); return; }
                var bodyStart = end + 4;
                if (buf.Count - bodyStart < length) break;   // wait for the rest of the body
                buf.RemoveRange(0, bodyStart + length);

                var began = DateTime.Now;
                var reply = matcher.Match(method, target, headers);
                var keep = version == "HTTP/1.1" ? Value("Connection")?.ToLowerInvariant() != "close" : Value("Connection")?.ToLowerInvariant() == "keep-alive";
                await Send(s, Encode(reply, keep));
                Hit?.Invoke(new MockHit(DateTime.Now, method.ToUpperInvariant(), target.Split('?', 2)[0], reply.Status, reply.ExampleName, (DateTime.Now - began).TotalMilliseconds));
                if (!keep) return;
            }
            int got;
            try { got = await s.ReadAsync(chunk, token); } catch { return; }
            if (got <= 0) return;
            buf.AddRange(chunk.AsSpan(0, got).ToArray());
        }
    }

    static async Task Send(NetworkStream s, byte[] data) { try { await s.WriteAsync(data); await s.FlushAsync(); } catch { } }

    public static byte[] Encode(MockMatcher.Reply r, bool keepAlive)
    {
        var reason = Http.Reason(r.Status);
        var sb = new StringBuilder($"HTTP/1.1 {r.Status} {(reason.Length > 0 ? reason : "Status")}\r\n");
        foreach (var h in r.Headers.Where(h => !h.Name.Contains('\r') && !h.Name.Contains('\n') && !h.Value.Contains('\r') && !h.Value.Contains('\n')))
            sb.Append(h.Name).Append(": ").Append(h.Value).Append("\r\n");
        sb.Append("Connection: ").Append(keepAlive ? "keep-alive" : "close").Append("\r\n\r\n");
        return [.. Encoding.UTF8.GetBytes(sb.ToString()), .. r.Body];
    }

    static byte[] Plain(int status, string text)
    {
        var body = Encoding.UTF8.GetBytes(text);
        return Encode(new MockMatcher.Reply { Status = status, Headers = { new("Content-Type", "text/plain; charset=utf-8"), new("Content-Length", body.Length.ToString()) }, Body = body }, false);
    }
}
