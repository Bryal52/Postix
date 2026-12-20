using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;

namespace Postix.Core;

/// "Was — now" between two responses: status, headers, and the body — field by field for JSON
/// (what was added, removed or changed, with its path), line by line for anything else. Same rules as on the Mac.
public static class ResponseDiff
{
    public enum Kind { Added, Removed, Changed }

    public sealed record Change(string Path, Kind Kind, string? Old, string? New);

    public enum Op { Same, Added, Removed }

    public sealed record Line(Op Op, string Text, int? OldNumber, int? NewNumber);

    public sealed class Result
    {
        public (int Old, int New)? Status { get; set; }
        public List<Change> Headers { get; set; } = new();
        /// Field changes when both bodies are JSON; null otherwise.
        public List<Change>? Fields { get; set; }
        /// Both bodies pretty-printed and compared line by line.
        public List<Line> Lines { get; set; } = new();
        /// The line diff was skipped: too large to compare quickly.
        public bool LinesTooLarge { get; set; }
        public bool Identical => Status == null && Headers.Count == 0 && (Fields?.Count ?? 0) == 0 && !Lines.Any(l => l.Op != Op.Same) && !LinesTooLarge;
    }

    /// Headers that differ on every call by nature; left out unless allHeaders.
    public static readonly HashSet<string> NoisyHeaders = new(StringComparer.OrdinalIgnoreCase)
    {
        "date", "age", "expires", "x-request-id", "x-amzn-requestid", "x-amz-cf-id", "cf-ray", "x-trace-id", "traceparent",
        "set-cookie", "etag", "last-modified", "x-runtime", "server-timing", "content-length", "keep-alive", "connection",
    };
    public const int MaxLines = 20_000;

    public static Result Compare(HttpResult old, HttpResult now, bool allHeaders = false)
    {
        var r = new Result();
        if (old.Status != now.Status) r.Status = (old.Status, now.Status);
        r.Headers = HeaderChanges(old.Headers, now.Headers, allHeaders);
        var a = Parse(old.Body); var b = Parse(now.Body);
        if (a is { } ja && b is { } jb) r.Fields = Json(ja, jb);
        var oldText = Text(old.Body, a); var newText = Text(now.Body, b);
        var ol = oldText.Length == 0 ? Array.Empty<string>() : oldText.Split('\n');
        var nl = newText.Length == 0 ? Array.Empty<string>() : newText.Split('\n');
        if (ol.Length > MaxLines || nl.Length > MaxLines) r.LinesTooLarge = !ol.SequenceEqual(nl);
        else r.Lines = Lines(ol, nl);
        return r;
    }

    // MARK: Headers

    static List<Change> HeaderChanges(List<Header> a, List<Header> b, bool allHeaders)
    {
        Dictionary<string, (string name, string value)> Map(List<Header> hs)
        {
            var d = new Dictionary<string, (string, string)>();
            foreach (var h in hs)
            {
                var k = h.Name.ToLowerInvariant();
                if (!allHeaders && NoisyHeaders.Contains(k)) continue;
                d[k] = d.TryGetValue(k, out var prev) ? (prev.Item1, prev.Item2 + ", " + h.Value) : (h.Name, h.Value);
            }
            return d;
        }
        var x = Map(a); var y = Map(b);
        var outList = new List<Change>();
        foreach (var k in x.Keys.Union(y.Keys).OrderBy(k => k, StringComparer.Ordinal))
        {
            var hasO = x.TryGetValue(k, out var o); var hasN = y.TryGetValue(k, out var n);
            if (hasO && hasN && o.value != n.value) outList.Add(new(n.name, Kind.Changed, o.value, n.value));
            else if (hasO && !hasN) outList.Add(new(o.name, Kind.Removed, o.value, null));
            else if (!hasO && hasN) outList.Add(new(n.name, Kind.Added, null, n.value));
        }
        return outList;
    }

    // MARK: JSON

    static JsonElement? Parse(byte[] d)
    {
        var i = 0;
        while (i < d.Length && d[i] is 0x20 or 0x0A or 0x0D or 0x09) i++;
        if (i >= d.Length || (d[i] != (byte)'{' && d[i] != (byte)'[')) return null;
        try { using var doc = JsonDocument.Parse(d); return doc.RootElement.Clone(); } catch { return null; }
    }

    public static List<Change> Json(JsonElement a, JsonElement b, string path = "$")
    {
        if (a.ValueKind == JsonValueKind.Object && b.ValueKind == JsonValueKind.Object)
        {
            var x = Props(a); var y = Props(b);
            var list = new List<Change>();
            foreach (var k in x.Keys.Union(y.Keys).OrderBy(k => k, StringComparer.Ordinal))
            {
                var p = path + Key(k);
                var hasO = x.TryGetValue(k, out var o); var hasN = y.TryGetValue(k, out var n);
                if (hasO && hasN) list.AddRange(Json(o, n, p));
                else if (hasO) list.Add(new(p, Kind.Removed, Render(o), null));
                else list.Add(new(p, Kind.Added, null, Render(n)));
            }
            return list;
        }
        if (a.ValueKind == JsonValueKind.Array && b.ValueKind == JsonValueKind.Array)
        {
            var list = new List<Change>();
            var xa = a.EnumerateArray().ToList(); var ya = b.EnumerateArray().ToList();
            for (int i = 0; i < Math.Max(xa.Count, ya.Count); i++)
            {
                var p = $"{path}[{i}]";
                if (i < xa.Count && i < ya.Count) list.AddRange(Json(xa[i], ya[i], p));
                else if (i < xa.Count) list.Add(new(p, Kind.Removed, Render(xa[i]), null));
                else list.Add(new(p, Kind.Added, null, Render(ya[i])));
            }
            return list;
        }
        var ro = Render(a); var rn = Render(b);
        return ro == rn ? new() : new() { new(path, Kind.Changed, ro, rn) };
    }

    static Dictionary<string, JsonElement> Props(JsonElement o)
    {
        var d = new Dictionary<string, JsonElement>(StringComparer.Ordinal);
        foreach (var p in o.EnumerateObject()) d[p.Name] = p.Value;
        return d;
    }

    static string Key(string k)
    {
        var ident = k.Length > 0 && k.All(c => char.IsLetterOrDigit(c) || c == '_' || c == '$') && !char.IsDigit(k[0]);
        return ident ? "." + k : "[" + Str(k) + "]";
    }

    static readonly JsonSerializerOptions StrOpts = new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };
    static string Str(string s) => JsonSerializer.Serialize(s, StrOpts);

    /// Compact JSON for one value with sorted keys, cut to 300 characters. `true` and `1` stay different.
    public static string Render(JsonElement v)
    {
        var sb = new StringBuilder();
        void W(JsonElement e)
        {
            switch (e.ValueKind)
            {
                case JsonValueKind.Object:
                    sb.Append('{');
                    var first = true;
                    foreach (var p in e.EnumerateObject().OrderBy(p => p.Name, StringComparer.Ordinal))
                    {
                        if (!first) sb.Append(','); first = false;
                        sb.Append(Str(p.Name)).Append(':'); W(p.Value);
                    }
                    sb.Append('}');
                    break;
                case JsonValueKind.Array:
                    sb.Append('[');
                    var f = true;
                    foreach (var x in e.EnumerateArray()) { if (!f) sb.Append(','); f = false; W(x); }
                    sb.Append(']');
                    break;
                case JsonValueKind.String: sb.Append(Str(e.GetString() ?? "")); break;
                case JsonValueKind.True: sb.Append("true"); break;
                case JsonValueKind.False: sb.Append("false"); break;
                case JsonValueKind.Null: sb.Append("null"); break;
                default: sb.Append(e.GetRawText()); break;
            }
        }
        W(v);
        var s = sb.ToString();
        return s.Length > 300 ? s[..300] + "…" : s;
    }

    // MARK: Lines

    static string Text(byte[] d, JsonElement? parsed)
    {
        if (parsed is { } p) return Pretty(p);
        var s = Encoding.UTF8.GetString(d);
        return XmlFormat.Pretty(s) ?? s;
    }

    /// Pretty JSON with sorted keys, so key order never shows up as a difference.
    static string Pretty(JsonElement e)
    {
        using var ms = new MemoryStream();
        using (var w = new Utf8JsonWriter(ms, new JsonWriterOptions { Indented = true, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping }))
        {
            void W(JsonElement x)
            {
                switch (x.ValueKind)
                {
                    case JsonValueKind.Object:
                        w.WriteStartObject();
                        foreach (var p in x.EnumerateObject().OrderBy(p => p.Name, StringComparer.Ordinal)) { w.WritePropertyName(p.Name); W(p.Value); }
                        w.WriteEndObject();
                        break;
                    case JsonValueKind.Array:
                        w.WriteStartArray();
                        foreach (var i in x.EnumerateArray()) W(i);
                        w.WriteEndArray();
                        break;
                    default: x.WriteTo(w); break;
                }
            }
            W(e);
        }
        return Encoding.UTF8.GetString(ms.ToArray());
    }

    /// Unified line diff (Myers): removed lines come before the added ones at each change.
    public static List<Line> Lines(IReadOnlyList<string> a, IReadOnlyList<string> b)
    {
        var (removed, inserted) = Edits(a, b);
        var list = new List<Line>(Math.Max(a.Count, b.Count) + 8);
        int i = 0, j = 0;
        while (i < a.Count || j < b.Count)
        {
            if (i < a.Count && removed.Contains(i)) { list.Add(new(Op.Removed, a[i], i + 1, null)); i++; }
            else if (j < b.Count && inserted.Contains(j)) { list.Add(new(Op.Added, b[j], null, j + 1)); j++; }
            else if (i < a.Count && j < b.Count) { list.Add(new(Op.Same, b[j], i + 1, j + 1)); i++; j++; }
            else if (i < a.Count) { list.Add(new(Op.Removed, a[i], i + 1, null)); i++; }
            else { list.Add(new(Op.Added, b[j], null, j + 1)); j++; }
        }
        return list;
    }

    /// Which old lines are removed and which new lines are inserted (shortest edit script).
    static (HashSet<int> removed, HashSet<int> inserted) Edits(IReadOnlyList<string> a, IReadOnlyList<string> b)
    {
        var removed = new HashSet<int>(); var inserted = new HashSet<int>();
        int start = 0, endA = a.Count, endB = b.Count;
        while (start < endA && start < endB && a[start] == b[start]) start++;
        while (endA > start && endB > start && a[endA - 1] == b[endB - 1]) { endA--; endB--; }
        int n = endA - start, m = endB - start;
        if (n == 0) { for (int j = start; j < endB; j++) inserted.Add(j); return (removed, inserted); }
        if (m == 0) { for (int i = start; i < endA; i++) removed.Add(i); return (removed, inserted); }

        // Lines as ints, so the inner loop compares numbers
        var ids = new Dictionary<string, int>(StringComparer.Ordinal);
        int Id(string s) { if (!ids.TryGetValue(s, out var v)) { v = ids.Count; ids[s] = v; } return v; }
        var x = new int[n]; var y = new int[m];
        for (int i = 0; i < n; i++) x[i] = Id(a[start + i]);
        for (int j = 0; j < m; j++) y[j] = Id(b[start + j]);

        const int maxD = 4000;   // beyond this the edit is huge anyway: everything in the middle changed
        var max = n + m;
        var v = new int[2 * max + 2];
        var trace = new List<int[]>();
        int found = -1;
        for (int d = 0; d <= Math.Min(max, maxD); d++)
        {
            var snap = new int[2 * d + 1];
            for (int k = -d; k <= d; k += 2)
            {
                int xi = k == -d || (k != d && v[max + k - 1] < v[max + k + 1]) ? v[max + k + 1] : v[max + k - 1] + 1;
                int yi = xi - k;
                while (xi < n && yi < m && x[xi] == y[yi]) { xi++; yi++; }
                v[max + k] = xi;
                if (xi >= n && yi >= m) { found = d; break; }
            }
            for (int k = -d; k <= d; k++) snap[k + d] = v[max + k];
            trace.Add(snap);
            if (found >= 0) break;
        }
        if (found < 0)
        {
            for (int i = start; i < endA; i++) removed.Add(i);
            for (int j = start; j < endB; j++) inserted.Add(j);
            return (removed, inserted);
        }
        // Walk back through the trace
        int cx = n, cy = m;
        for (int d = found; d > 0; d--)
        {
            var prev = trace[d - 1];
            int k = cx - cy;
            int V(int kk) => prev[kk + d - 1];
            bool down = k == -d || (k != d && V(k - 1) < V(k + 1));   // down = a line inserted, right = a line removed
            int pk = down ? k + 1 : k - 1;
            int px = V(pk), py = px - pk;
            while (cx > px && cy > py) { cx--; cy--; }   // the diagonal run back to the edit
            if (down) inserted.Add(start + py); else removed.Add(start + px);
            cx = px; cy = py;
        }
        return (removed, inserted);
    }
}
