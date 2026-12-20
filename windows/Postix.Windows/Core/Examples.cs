using System.Text;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace Postix.Core;

/// A response saved next to its request (Postman's "Example"): what was asked and what came back.
/// The request part keeps the template as written ({{variables}} unresolved), so no resolved secrets end up in the file.
public sealed class ResponseExample
{
    public sealed class RequestPart
    {
        public string Method { get; set; } = "GET";
        public string Url { get; set; } = "";
        public List<Header> Headers { get; set; } = new();
        public string? Body { get; set; }

        /// The request as written in the editor: enabled headers, body text for text modes.
        public static RequestPart From(RequestSpec spec)
        {
            var b = spec.Body;
            return new RequestPart
            {
                Method = spec.Method, Url = spec.Url,
                Headers = spec.Headers.Where(h => h.Enabled && h.Key.Length > 0).Select(h => new Header(h.Key, h.Value)).ToList(),
                Body = b.Mode switch
                {
                    BodyMode.raw => b.Raw,
                    BodyMode.graphql => b.GraphqlQuery,
                    BodyMode.urlencoded => string.Join("&", b.Urlencoded.Where(f => f.Enabled && f.Key.Length > 0).Select(f => f.Key + "=" + f.Value)),
                    _ => null,
                },
            };
        }
    }

    /// Bodies bigger than this are cut when an example is saved.
    public const int BodyLimit = 1 << 20;

    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "Example";
    public DateTime Date { get; set; } = DateTime.Now;
    public RequestPart Request { get; set; } = new();
    public int Status { get; set; } = 200;
    public List<Header> Headers { get; set; } = new();
    /// UTF-8 text, or base64 when Binary is set.
    public string Body { get; set; } = "";
    public bool Binary { get; set; }
    /// The response was longer than BodyLimit and was cut.
    public bool Truncated { get; set; }
    /// How long the original response took, if known.
    public double DurationMs { get; set; }

    public ResponseExample() { }

    public ResponseExample(string name, RequestPart request, int status, List<Header> headers, byte[] body)
    {
        Name = name; Request = request; Status = status; Headers = headers;
        var cut = body.Length > BodyLimit;
        var kept = cut ? body[..BodyLimit] : body;
        Truncated = cut;
        if (Utf8(kept) is { } text) Body = text;
        else if (cut && Utf8Prefix(kept) is { } t2) Body = t2;
        else { Body = Convert.ToBase64String(kept); Binary = true; }
    }

    /// The body as bytes, exactly as the mock server serves it.
    [JsonIgnore] public byte[] BodyData
    {
        get
        {
            if (!Binary) return Encoding.UTF8.GetBytes(Body);
            try { return Convert.FromBase64String(Body); } catch { return Array.Empty<byte>(); }
        }
    }

    public string? Header(string name) => Headers.FirstOrDefault(h => h.Name.Equals(name, StringComparison.OrdinalIgnoreCase))?.Value;

    static readonly UTF8Encoding Strict = new(false, true);
    static string? Utf8(byte[] b) { try { return Strict.GetString(b); } catch { return null; } }
    /// A cut in the middle of a multi-byte character: drop up to 3 trailing bytes.
    static string? Utf8Prefix(byte[] d)
    {
        for (int drop = 1; drop <= 3 && d.Length > drop; drop++)
            if (Utf8(d[..^drop]) is { } s) return s;
        return null;
    }

    public HttpResult AsResult() => new()
    {
        Status = Status, Reason = Http.Reason(Status), Headers = Headers.Select(h => new Header(h.Name, h.Value)).ToList(),
        Body = BodyData, DurationMs = DurationMs, ReceivedAt = Date,
    };
}

public static class ExampleExtensions
{
    /// Every example in the collection with the request it belongs to.
    public static IEnumerable<(Node request, ResponseExample example)> AllExamples(this RequestCollection c) =>
        c.AllNodes().Where(n => !n.IsFolder).SelectMany(n => (n.Examples ?? new()).Select(e => (n, e)));

    /// The request that owns an example.
    public static Node? RequestOwning(this RequestCollection c, Guid exampleId) =>
        c.AllNodes().FirstOrDefault(n => n.Examples?.Any(e => e.Id == exampleId) == true);

    public static (RequestCollection collection, Node request, ResponseExample example)? Example(this Workspace ws, Guid id)
    {
        foreach (var c in ws.Collections)
            if (c.RequestOwning(id) is { } n && n.Examples!.FirstOrDefault(e => e.Id == id) is { } e) return (c, n, e);
        return null;
    }

    /// Fresh ids for every example under the nodes (after Duplicate).
    public static void RenewExampleIds(this Node n)
    {
        foreach (var e in n.Examples ?? new()) e.Id = Guid.NewGuid();
        foreach (var c in n.Items) c.RenewExampleIds();
    }
}

/// Postman v2.1 keeps examples in an item's "response" array.
public static class PostmanExamples
{
    static string S(JsonNode? n) => n switch
    {
        null => "",
        JsonValue v when v.TryGetValue<string>(out var s) => s,
        JsonValue v => v.ToJsonString(),
        _ => n.ToJsonString(),
    };

    public static List<ResponseExample>? Import(JsonNode? any, RequestSpec fallback)
    {
        if (any is not JsonArray a || a.Count == 0) return null;
        var list = a.OfType<JsonObject>().Select(o => One(o, fallback)).ToList();
        return list.Count == 0 ? null : list;
    }

    static ResponseExample One(JsonObject o, RequestSpec fallback)
    {
        var req = ResponseExample.RequestPart.From(fallback);
        switch (o["originalRequest"])
        {
            case JsonValue v: req.Url = S(v); break;
            case JsonObject r:
                if (r["method"] is { } m) req.Method = S(m).ToUpperInvariant();
                if (r["url"] is JsonObject u) req.Url = S(u["raw"]); else if (r["url"] is JsonValue uv) req.Url = S(uv);
                if (r["header"] is JsonArray hs)
                    req.Headers = hs.OfType<JsonObject>().Where(h => !(h["disabled"] is JsonValue dv && dv.TryGetValue<bool>(out var dis) && dis))
                        .Select(h => new Header(S(h["key"]), S(h["value"]))).ToList();
                if (r["body"] is JsonObject b)
                    req.Body = S(b["mode"]) switch { "raw" => S(b["raw"]), "graphql" => S(b["graphql"]?["query"]), _ => null };
                break;
        }
        var code = o["code"] is JsonValue cv && cv.TryGetValue<int>(out var ci) ? ci : int.TryParse(S(o["code"]), out var cs) ? cs : 200;
        var headers = o["header"] is JsonArray ha ? ha.OfType<JsonObject>().Select(h => new Header(S(h["key"]), S(h["value"]))).ToList() : new List<Header>();
        var body = S(o["body"]);
        byte[] data;
        if (o["_postix_base64"] is JsonValue bv && bv.TryGetValue<bool>(out var isB) && isB) { try { data = Convert.FromBase64String(body); } catch { data = Encoding.UTF8.GetBytes(body); } }
        else data = Encoding.UTF8.GetBytes(body);
        var e = new ResponseExample(o["name"] is JsonValue nv && nv.TryGetValue<string>(out var name) ? name : code.ToString(), req, code, headers, data);
        if (o["id"] is JsonValue iv && iv.TryGetValue<string>(out var ids) && Guid.TryParse(ids, out var id)) e.Id = id;
        if (o["_postix_truncated"] is JsonValue tv && tv.TryGetValue<bool>(out var tr) && tr) e.Truncated = true;
        return e;
    }

    public static JsonArray Export(List<ResponseExample> examples) => new(examples.Select(e =>
    {
        var orig = new JsonObject
        {
            ["method"] = e.Request.Method, ["url"] = e.Request.Url,
            ["header"] = new JsonArray(e.Request.Headers.Select(h => (JsonNode)new JsonObject { ["key"] = h.Name, ["value"] = h.Value }).ToArray()),
        };
        if (e.Request.Body is { } b) orig["body"] = new JsonObject { ["mode"] = "raw", ["raw"] = b };
        var o = new JsonObject
        {
            ["id"] = e.Id.ToString(),
            ["name"] = e.Name,
            ["originalRequest"] = orig,
            ["status"] = Http.Reason(e.Status) is { Length: > 0 } r ? r : "Status " + e.Status,
            ["code"] = e.Status,
            ["header"] = new JsonArray(e.Headers.Select(h => (JsonNode)new JsonObject { ["key"] = h.Name, ["value"] = h.Value }).ToArray()),
            ["body"] = e.Body,
            ["_postman_previewlanguage"] = Preview(e.Header("Content-Type") ?? ""),
        };
        if (e.Binary) o["_postix_base64"] = true;
        if (e.Truncated) o["_postix_truncated"] = true;
        return (JsonNode)o;
    }).ToArray());

    static string Preview(string contentType)
    {
        var t = contentType.ToLowerInvariant();
        return t.Contains("json") ? "json" : t.Contains("xml") ? "xml" : t.Contains("html") ? "html" : "text";
    }
}
