using System.Net;
using System.Net.Http.Headers;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading.Channels;

namespace Postix.Core.Grpc;

/// Where to connect: host, port, TLS (h2 by ALPN) or plaintext with prior knowledge (h2c).
public sealed record GrpcTarget(string Host, int Port, bool Tls, bool Insecure = false)
{
    public string Authority => Host.Contains(':') ? $"[{Host}]:{Port}" : $"{Host}:{Port}";
}

public static class Grpc
{
    public static readonly string[] StatusNames =
    {
        "OK", "CANCELLED", "UNKNOWN", "INVALID_ARGUMENT", "DEADLINE_EXCEEDED", "NOT_FOUND", "ALREADY_EXISTS", "PERMISSION_DENIED",
        "RESOURCE_EXHAUSTED", "FAILED_PRECONDITION", "ABORTED", "OUT_OF_RANGE", "UNIMPLEMENTED", "INTERNAL", "UNAVAILABLE", "DATA_LOSS",
        "UNAUTHENTICATED",
    };
    public static string StatusName(int c) => c >= 0 && c < StatusNames.Length ? StatusNames[c] : $"CODE {c}";

    static Grpc() { AppContext.SetSwitch("System.Net.Http.SocketsHttpHandler.Http2UnencryptedSupport", true); }

    /// "localhost:50051", "grpcs://api.example.com", "https://host:8443" → where to connect.
    public static GrpcTarget Target(string text, bool insecure = false)
    {
        var s = text.Trim();
        if (s.Length == 0) throw new GrpcException("Enter the server address, like localhost:50051");
        var tls = false;
        foreach (var (prefix, t) in new[] { ("grpcs://", true), ("https://", true), ("grpc://", false), ("http://", false) })
            if (s.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) { tls = t; s = s[prefix.Length..]; }
        var slash = s.IndexOf('/');
        if (slash >= 0) s = s[..slash];
        string host = s; var port = tls ? 443 : 80;
        if (s.StartsWith('[') && s.IndexOf(']') is var close and > 0)
        {
            host = s[1..close];
            var rest = s[(close + 1)..];
            if (rest.StartsWith(':') && int.TryParse(rest[1..], out var p0)) port = p0;
        }
        else if (s.LastIndexOf(':') is var colon and >= 0)
        {
            host = s[..colon];
            if (!int.TryParse(s[(colon + 1)..], out var p) || p <= 0 || p >= 65536) throw new GrpcException($"Bad port in \"{text}\"");
            port = p;
        }
        if (host.Length == 0) throw new GrpcException("Enter the server address, like localhost:50051");
        return new GrpcTarget(host, port, tls, insecure);
    }

    /// "Message" frames: 1 byte compressed flag, 4 bytes big-endian length, the protobuf bytes.
    public static byte[] Frame(byte[] message)
    {
        var d = new byte[5 + message.Length];
        var n = message.Length;
        d[1] = (byte)(n >> 24); d[2] = (byte)(n >> 16); d[3] = (byte)(n >> 8); d[4] = (byte)n;
        message.CopyTo(d, 5);
        return d;
    }

    public static string TimeoutHeader(double seconds)
    {
        var ms = (long)Math.Ceiling(seconds * 1000);
        return ms < 100_000_000 ? $"{ms}m" : $"{(long)Math.Ceiling(seconds)}S";
    }

    public static string PercentDecode(string s)
    {
        try { return Uri.UnescapeDataString(s); } catch { return s; }
    }

    /// Words for a failure to reach the server.
    public static string Explain(Exception e, GrpcTarget t)
    {
        for (var x = e; x != null; x = x.InnerException)
        {
            if (x is SocketException se)
            {
                if (se.SocketErrorCode == SocketError.ConnectionRefused) return $"Could not connect to {t.Authority}: nothing answered there. Is the server running?";
                if (se.SocketErrorCode is SocketError.HostNotFound or SocketError.NoData or SocketError.TryAgain) return $"Could not find host \"{t.Host}\"";
            }
            if (x is AuthenticationException ae)
                return $"TLS failed with {t.Authority} ({ae.Message}). If the server is plaintext, turn TLS off; for a self-signed certificate, allow insecure.";
        }
        var inner = e;
        while (inner.InnerException != null) inner = inner.InnerException;
        return $"{t.Authority}: {inner.Message}";
    }
}

/// One RPC over .NET's HTTP/2: length-prefixed protobuf messages, metadata, deadline, status in the trailers.
public sealed class GrpcCall : IDisposable
{
    public abstract record Update;
    public sealed record Headers(List<(string Name, string Value)> List) : Update;
    public sealed record Message(byte[] Data) : Update;
    public sealed record Finished(int Code, string Text, List<(string Name, string Value)> Trailers, bool BeforeHeaders) : Update
    {
        public bool Ok => Code == 0;
        public string Name => Grpc.StatusName(Code);
    }

    readonly GrpcTarget target;
    readonly string path;
    readonly List<(string, string)> metadata;
    readonly double? timeout;
    readonly X509Certificate2? identity;
    readonly Channel<byte[]> outgoing = Channel.CreateUnbounded<byte[]>();
    readonly CancellationTokenSource cts = new();
    HttpClient? client;
    int finished;
    public Action<Update>? OnUpdate;

    static GrpcCall() => AppContext.SetSwitch("System.Net.Http.SocketsHttpHandler.Http2UnencryptedSupport", true);

    public const uint MaxMessage = 64u << 20;
    public const long MaxTotal = 256L << 20;

    /// `path` is "package.Service/Method".
    public GrpcCall(GrpcTarget target, string path, IEnumerable<(string, string)> metadata, double? timeout, X509Certificate2? identity = null)
    {
        this.target = target;
        this.path = path.StartsWith('/') ? path : "/" + path;
        this.metadata = metadata.ToList();
        this.timeout = timeout;
        this.identity = identity;
    }

    /// Starts the request; updates come through OnUpdate (on a pool thread).
    public void Start()
    {
        // Header/trailer blocks are capped (64 KB) so a server can't flood them.
        var handler = new SocketsHttpHandler { UseProxy = false, AllowAutoRedirect = false, EnableMultipleHttp2Connections = false, MaxResponseHeadersLength = 64 };
        if (target.Tls)
        {
            handler.SslOptions = new SslClientAuthenticationOptions
            {
                ApplicationProtocols = new List<SslApplicationProtocol> { SslApplicationProtocol.Http2 },
                RemoteCertificateValidationCallback = target.Insecure ? (_, _, _, _) => true : null,
            };
            if (identity != null) handler.SslOptions.ClientCertificates = new X509CertificateCollection { identity };
        }
        client = new HttpClient(handler) { Timeout = Timeout.InfiniteTimeSpan };
        var req = new HttpRequestMessage(HttpMethod.Post, $"{(target.Tls ? "https" : "http")}://{target.Authority}{path}")
        {
            Version = HttpVersion.Version20,
            VersionPolicy = HttpVersionPolicy.RequestVersionExact,
            Content = new StreamingContent(outgoing.Reader),
        };
        req.Content.Headers.ContentType = new MediaTypeHeaderValue("application/grpc");
        req.Headers.TryAddWithoutValidation("te", "trailers");
        req.Headers.TryAddWithoutValidation("user-agent", "postix-grpc/1.0");
        req.Headers.TryAddWithoutValidation("grpc-accept-encoding", "identity");
        if (timeout is > 0) req.Headers.TryAddWithoutValidation("grpc-timeout", Grpc.TimeoutHeader(timeout.Value));
        foreach (var (k, v) in metadata)
        {
            var key = k.Trim().ToLowerInvariant();
            if (key.Length == 0 || key.StartsWith(':') || key is "content-type" or "te" or "grpc-timeout") continue;
            req.Headers.TryAddWithoutValidation(key, v);
        }
        _ = Task.Run(() => Run(req));
    }

    /// One message; `last` half-closes our side (unary and server streaming send one and close).
    public void Send(byte[] message, bool last)
    {
        outgoing.Writer.TryWrite(Grpc.Frame(message));
        if (last) outgoing.Writer.TryComplete();
    }

    /// Ends our side of a client-streaming or bidirectional call.
    public void CloseSend() => outgoing.Writer.TryComplete();

    public void Cancel()
    {
        Finish(new Finished(1, "Cancelled", new(), false));
        cts.Cancel();
    }

    void Finish(Finished f)
    {
        if (Interlocked.Exchange(ref finished, 1) == 1) return;
        outgoing.Writer.TryComplete();
        OnUpdate?.Invoke(f);
    }

    static List<(string, string)> List(HttpHeaders h) =>
        h.SelectMany(kv => kv.Value.Select(v => (kv.Key.ToLowerInvariant(), v))).ToList();

    async Task Run(HttpRequestMessage req)
    {
        HttpResponseMessage resp;
        try { resp = await client!.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, cts.Token); }
        catch (Exception e)
        {
            if (cts.IsCancellationRequested) { Finish(new Finished(1, "Cancelled", new(), true)); return; }
            Finish(new Finished(14, Grpc.Explain(e, target), new(), true));
            return;
        }
        var headers = List(resp.Headers).Concat(List(resp.Content.Headers)).ToList();
        if ((int)resp.StatusCode != 200)
        {
            Finish(new Finished(HttpToGrpc((int)resp.StatusCode), $"HTTP status {(int)resp.StatusCode} — is this a gRPC endpoint?", headers, false));
            return;
        }
        var ct = resp.Content.Headers.ContentType?.MediaType ?? "";
        if (!ct.StartsWith("application/grpc", StringComparison.Ordinal))
        {
            Finish(new Finished(2, $"The server answered {(ct.Length == 0 ? "without a content type" : ct)}, not gRPC", headers, false));
            return;
        }
        if (headers.Any(h => h.Item1 == "grpc-status"))   // trailers-only response (errors)
        {
            OnUpdate?.Invoke(new Headers(headers.Where(h => h.Item1 is not ("grpc-status" or "grpc-message")).ToList()));
            Trailers(headers);
            return;
        }
        OnUpdate?.Invoke(new Headers(headers));
        try
        {
            await using var stream = await resp.Content.ReadAsStreamAsync(cts.Token);
            var head = new byte[5];
            long received = 0;
            while (true)
            {
                if (!await ReadExactly(stream, head, cts.Token)) break;
                var n = (uint)(head[1] << 24 | head[2] << 16 | head[3] << 8 | head[4]);
                // Limits against a server that floods: one message, and everything in one call.
                if (n > MaxMessage)
                {
                    Finish(new Finished(8, $"The server announced a {n >> 20} MB message; Postix reads up to {MaxMessage >> 20} MB", new(), false));
                    cts.Cancel(); return;
                }
                received += 5 + n;
                if (received > MaxTotal)
                {
                    Finish(new Finished(8, $"The server sent more than {MaxTotal >> 20} MB in this call, stopped", new(), false));
                    cts.Cancel(); return;
                }
                var msg = new byte[n];
                if (n > 0 && !await ReadExactly(stream, msg, cts.Token)) { Finish(new Finished(13, "The server ended a message in the middle", new(), false)); return; }
                if (head[0] != 0) { Finish(new Finished(13, "The server sent a compressed message, which Postix can't read yet", new(), false)); return; }
                OnUpdate?.Invoke(new Message(msg));
            }
        }
        catch (Exception e)
        {
            if (cts.IsCancellationRequested) return;
            Finish(new Finished(13, $"The stream broke: {e.InnerException?.Message ?? e.Message}", new(), false));
            return;
        }
        var trailers = List(resp.TrailingHeaders);
        if (!trailers.Any(t => t.Item1 == "grpc-status")) { Finish(new Finished(13, "The server ended the stream without a status", trailers, false)); return; }
        Trailers(trailers);
    }

    void Trailers(List<(string, string)> h)
    {
        var code = int.TryParse(h.FirstOrDefault(x => x.Item1 == "grpc-status").Item2, out var c) ? c : 2;
        var msg = Grpc.PercentDecode(h.FirstOrDefault(x => x.Item1 == "grpc-message").Item2 ?? "");
        Finish(new Finished(code, msg, h, false));
    }

    static async Task<bool> ReadExactly(Stream s, byte[] buf, CancellationToken ct)
    {
        var got = 0;
        while (got < buf.Length)
        {
            var n = await s.ReadAsync(buf.AsMemory(got), ct);
            if (n == 0) return got == 0 ? false : throw new IOException("truncated");
            got += n;
        }
        return true;
    }

    /// gRPC's mapping of HTTP statuses when a proxy answers instead of the server.
    static int HttpToGrpc(int s) => s switch { 400 => 13, 401 => 16, 403 => 7, 404 => 12, 429 or 502 or 503 or 504 => 14, _ => 2 };

    public void Dispose() { cts.Cancel(); client?.Dispose(); }

    /// The request body: framed messages as they are sent, until our side is closed.
    sealed class StreamingContent(ChannelReader<byte[]> reader) : HttpContent
    {
        protected override async Task SerializeToStreamAsync(Stream stream, TransportContext? context)
        {
            await foreach (var chunk in reader.ReadAllAsync())
            {
                await stream.WriteAsync(chunk);
                await stream.FlushAsync();
            }
        }
        protected override bool TryComputeLength(out long length) { length = -1; return false; }
    }
}

/// Updates of one call, awaited one by one (reflection, tests).
public sealed class GrpcUpdates
{
    readonly Channel<GrpcCall.Update> ch = Channel.CreateUnbounded<GrpcCall.Update>();
    public void Push(GrpcCall.Update u) => ch.Writer.TryWrite(u);
    public async Task<GrpcCall.Update> Next(double timeoutSeconds)
    {
        using var t = new CancellationTokenSource(TimeSpan.FromSeconds(timeoutSeconds));
        try { return await ch.Reader.ReadAsync(t.Token); }
        catch (OperationCanceledException) { throw new GrpcException($"No answer in {(int)timeoutSeconds} s"); }
    }
}

/// Server reflection: grpc.reflection v1, then v1alpha.
public static class GrpcReflection
{
    sealed class Unimplemented(string m) : Exception(m);

    public static async Task<ProtoSchema> Schema(GrpcTarget target, IEnumerable<(string, string)>? metadata = null, X509Certificate2? identity = null, double timeout = 15)
    {
        var last = "";
        foreach (var v in new[] { "v1", "v1alpha" })
        {
            try { return await Run(target, $"grpc.reflection.{v}.ServerReflection/ServerReflectionInfo", metadata ?? Array.Empty<(string, string)>(), identity, timeout); }
            catch (Unimplemented e) { last = e.Message; }
        }
        throw new GrpcException($"The server has no reflection service ({last}). Load its .proto file instead.");
    }

    static async Task<ProtoSchema> Run(GrpcTarget target, string path, IEnumerable<(string, string)> metadata, X509Certificate2? identity, double timeout)
    {
        var box = new GrpcUpdates();
        using var call = new GrpcCall(target, path, metadata, timeout, identity) { };
        call.OnUpdate = box.Push;
        call.Start();
        async Task<byte[]> Ask(List<byte> request)
        {
            call.Send(request.ToArray(), false);
            while (true)
            {
                switch (await box.Next(timeout))
                {
                    case GrpcCall.Message m: return m.Data;
                    case GrpcCall.Finished f:
                        if (f.BeforeHeaders) throw new GrpcException(f.Text);
                        if (f.Code == 12) throw new Unimplemented(f.Text.Length == 0 ? "UNIMPLEMENTED" : f.Text);
                        throw new GrpcException($"Reflection failed: {f.Name}{(f.Text.Length == 0 ? "" : " — " + f.Text)}");
                }
            }
        }
        var listReq = new List<byte>();
        ProtoWire.Bytes(7, Array.Empty<byte>(), listReq);   // list_services
        var services = ListServices(await Ask(listReq));
        var files = new Dictionary<string, byte[]>();
        foreach (var svc in services.Where(s => !s.StartsWith("grpc.reflection.")))
        {
            var req = new List<byte>();
            ProtoWire.Bytes(4, Encoding.UTF8.GetBytes(svc), req);   // file_containing_symbol
            foreach (var f in FileDescriptors(await Ask(req)))
            {
                var r = new ProtoWire.Reader(f);
                var name = "";
                while (!r.AtEnd)
                {
                    var (n, w) = r.Tag();
                    if (n == 1 && w == 2) { name = ProtoWire.Utf8(r.LengthDelimited()); break; }
                    r.Skip(w, n);
                }
                files.TryAdd(name, f);
            }
        }
        call.CloseSend();
        call.Cancel();
        return ProtoDescriptors.FromFiles(Order(files));
    }

    /// Dependencies first, so every file's imports are there when it is read.
    static List<byte[]> Order(Dictionary<string, byte[]> files)
    {
        var deps = new Dictionary<string, List<string>>();
        foreach (var (name, d) in files)
        {
            var r = new ProtoWire.Reader(d);
            var list = new List<string>();
            while (!r.AtEnd)
            {
                var (n, w) = r.Tag();
                if (n == 3 && w == 2) list.Add(ProtoWire.Utf8(r.LengthDelimited())); else r.Skip(w, n);
            }
            deps[name] = list;
        }
        var o = new List<byte[]>();
        var done = new HashSet<string>();
        void Visit(string n)
        {
            if (!files.TryGetValue(n, out var d) || !done.Add(n)) return;
            foreach (var x in deps.GetValueOrDefault(n) ?? new()) Visit(x);
            o.Add(d);
        }
        foreach (var n in files.Keys.OrderBy(k => k, StringComparer.Ordinal)) Visit(n);
        return o;
    }

    static List<string> ListServices(byte[] response)
    {
        var r = new ProtoWire.Reader(response);
        var o = new List<string>();
        while (!r.AtEnd)
        {
            var (n, w) = r.Tag();
            if (n == 6 && w == 2)
            {
                var l = new ProtoWire.Reader(r.LengthDelimited());
                while (!l.AtEnd)
                {
                    var (ln, lw) = l.Tag();
                    if (ln == 1 && lw == 2)
                    {
                        var s = new ProtoWire.Reader(l.LengthDelimited());
                        while (!s.AtEnd) { var (sn, sw) = s.Tag(); if (sn == 1 && sw == 2) o.Add(ProtoWire.Utf8(s.LengthDelimited())); else s.Skip(sw, sn); }
                    }
                    else l.Skip(lw, ln);
                }
            }
            else if (n == 7 && w == 2) throw new GrpcException($"Reflection error: {ErrorText(r.LengthDelimited())}");
            else r.Skip(w, n);
        }
        return o;
    }

    static List<byte[]> FileDescriptors(byte[] response)
    {
        var r = new ProtoWire.Reader(response);
        var o = new List<byte[]>();
        while (!r.AtEnd)
        {
            var (n, w) = r.Tag();
            if (n == 4 && w == 2)
            {
                var f = new ProtoWire.Reader(r.LengthDelimited());
                while (!f.AtEnd) { var (fn, fw) = f.Tag(); if (fn == 1 && fw == 2) o.Add(f.LengthDelimited()); else f.Skip(fw, fn); }
            }
            else if (n == 7 && w == 2) throw new GrpcException($"Reflection error: {ErrorText(r.LengthDelimited())}");
            else r.Skip(w, n);
        }
        return o;
    }

    static string ErrorText(byte[] d)
    {
        var r = new ProtoWire.Reader(d);
        int code = 0; var msg = "";
        try
        {
            while (!r.AtEnd)
            {
                var (n, w) = r.Tag();
                if (n == 1 && w == 0) code = (int)r.Varint();
                else if (n == 2 && w == 2) msg = ProtoWire.Utf8(r.LengthDelimited());
                else r.Skip(w, n);
            }
        }
        catch { }
        return $"{Grpc.StatusName(code)} {msg}";
    }
}
