using System.Globalization;
using System.Text;
using System.Text.Json;

namespace Postix.Core.Grpc;

/// JSON ⇄ protobuf binary for a message type, following the proto3 JSON mapping (same rules and output as the Mac's
/// ProtoJSON): lowerCamel or original field names, int64 as strings, enums by name, bytes as base64, well-known types.
public sealed class ProtoJson(ProtoSchema schema)
{
    public ProtoSchema Schema { get; } = schema;
    static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

    // MARK: JSON → binary

    public byte[] Encode(string json, string type)
    {
        var t = json.Trim();
        if (t.Length == 0) return Encode(JsonDocument.Parse("{}").RootElement, type, "").ToArray();
        JsonDocument doc;
        try { doc = JsonDocument.Parse(t); }
        catch (JsonException e) { throw new GrpcException($"The message is not valid JSON: {e.Message}"); }
        using (doc) return Encode(doc.RootElement, type, "").ToArray();
    }

    ProtoMessage Message(string type) => Schema.Messages.TryGetValue(type, out var m) ? m : throw new GrpcException($"Unknown message type {type}");

    static string Where(string path, string type) => path.Length == 0 ? $"The message ({type})" : path;

    public List<byte> Encode(JsonElement value, string type, string path)
    {
        if (EncodeWellKnown(value, type, path) is { } wkt) return wkt;
        var m = Message(type);
        if (value.ValueKind != JsonValueKind.Object) throw new GrpcException($"{Where(path, type)} must be a JSON object");
        var o = new List<byte>();
        var oneofSet = new Dictionary<int, string>();
        var pairs = new List<(ProtoField F, JsonElement V)>();
        foreach (var p in value.EnumerateObject())
        {
            var f = m.Field(p.Name) ?? throw new GrpcException(
                $"Unknown field \"{p.Name}\" in {m.FullName}{(path.Length == 0 ? "" : " at " + path)}. Fields: {string.Join(", ", m.Fields.Select(x => x.JsonName))}");
            pairs.Add((f, p.Value));
        }
        foreach (var (f, v) in pairs.OrderBy(x => x.F.Number))
        {
            var p = path.Length == 0 ? f.JsonName : path + "." + f.JsonName;
            if (v.ValueKind == JsonValueKind.Null && f.TypeName != "google.protobuf.Value") continue;
            if (f.Oneof is { } oi && !f.Proto3Optional)
            {
                if (oneofSet.TryGetValue(oi, out var other)) throw new GrpcException($"{p}: only one of {other} and {f.JsonName} can be set (oneof {m.Oneofs[oi]})");
                oneofSet[oi] = f.JsonName;
            }
            Field(f, v, p, o);
        }
        return o;
    }

    void Field(ProtoField f, JsonElement v, string path, List<byte> o)
    {
        if (f.IsRepeated && f.TypeName is { } et && Schema.Messages.TryGetValue(et, out var em) && em.IsMapEntry)
        {
            if (v.ValueKind != JsonValueKind.Object) throw new GrpcException($"{path} must be a JSON object (map)");
            foreach (var p in v.EnumerateObject().OrderBy(x => x.Name, StringComparer.Ordinal))
            {
                var e = new List<byte>();
                var kp = $"{path}[\"{p.Name}\"]";
                SingleKey(em.Fields[0], p.Name, path, kp, e);
                Single(em.Fields[1], p.Value, kp, e);
                ProtoWire.Bytes(f.Number, e, o);
            }
            return;
        }
        if (f.IsRepeated)
        {
            if (v.ValueKind != JsonValueKind.Array) throw new GrpcException($"{path} must be an array");
            var i = 0;
            if (f.Packed)
            {
                var packed = new List<byte>();
                foreach (var x in v.EnumerateArray()) Scalar(f, x, $"{path}[{i++}]", packed);
                if (i > 0) ProtoWire.Bytes(f.Number, packed, o);
            }
            else foreach (var x in v.EnumerateArray()) Single(f, x, $"{path}[{i++}]", o);
            return;
        }
        Single(f, v, path, o);
    }

    /// A map key comes as a JSON object key (always text).
    void SingleKey(ProtoField f, string key, string mapPath, string path, List<byte> o)
    {
        if (f.Kind == ProtoKind.@string) { ProtoWire.Bytes(f.Number, Encoding.UTF8.GetBytes(key), o); return; }
        if (f.Kind == ProtoKind.@bool)
        {
            if (key is not ("true" or "false")) throw new GrpcException($"{mapPath}: map key \"{key}\" must be true or false");
            ProtoWire.Tag(f.Number, 0, o); ProtoWire.Varint(key == "true" ? 1UL : 0, o);
            return;
        }
        ProtoWire.Tag(f.Number, WireType(f.Kind), o);
        Scalar(f, new KeyValue(key), path, o);
    }

    /// One value with its tag.
    void Single(ProtoField f, JsonElement v, string path, List<byte> o)
    {
        switch (f.Kind)
        {
            case ProtoKind.message or ProtoKind.group:
                ProtoWire.Bytes(f.Number, Encode(v, f.TypeName ?? "", path), o);
                break;
            case ProtoKind.@string:
                if (v.ValueKind != JsonValueKind.String) throw new GrpcException($"{path} must be a string");
                ProtoWire.Bytes(f.Number, Encoding.UTF8.GetBytes(v.GetString()!), o);
                break;
            case ProtoKind.bytes:
                ProtoWire.Bytes(f.Number, Base64(v, path), o);
                break;
            default:
                ProtoWire.Tag(f.Number, WireType(f.Kind), o);
                Scalar(f, new KeyValue(v), path, o);
                break;
        }
    }

    static int WireType(ProtoKind k) => k switch
    {
        ProtoKind.@double or ProtoKind.fixed64 or ProtoKind.sfixed64 => 1,
        ProtoKind.@float or ProtoKind.fixed32 or ProtoKind.sfixed32 => 5,
        ProtoKind.@string or ProtoKind.bytes or ProtoKind.message => 2,
        ProtoKind.group => 3,
        _ => 0,
    };

    /// A JSON value or a map key string, read the same way.
    readonly struct KeyValue
    {
        public readonly JsonElement? E;
        public readonly string? Key;
        public KeyValue(JsonElement e) { E = e; Key = null; }
        public KeyValue(string k) { E = null; Key = k; }
        public string? Str => Key ?? (E is { ValueKind: JsonValueKind.String } e ? e.GetString() : null);
        public bool IsNumber => E is { ValueKind: JsonValueKind.Number };
        public bool? Bool => E is { ValueKind: JsonValueKind.True } ? true : E is { ValueKind: JsonValueKind.False } ? false : null;
    }
    void Scalar(ProtoField f, JsonElement v, string path, List<byte> o) => Scalar(f, new KeyValue(v), path, o);

    /// The value alone (no tag): numbers, bools, enums.
    void Scalar(ProtoField f, KeyValue v, string path, List<byte> o)
    {
        switch (f.Kind)
        {
            case ProtoKind.@bool:
                if (v.Bool is not { } b) throw new GrpcException($"{path} must be true or false");
                ProtoWire.Varint(b ? 1UL : 0, o);
                break;
            case ProtoKind.@enum:
            {
                Schema.Enums.TryGetValue(f.TypeName ?? "", out var e);
                if (v.Str is { } s && !v.IsNumber)
                {
                    var n = e?.NumberOf(s) ?? throw new GrpcException(
                        $"{path}: \"{s}\" is not a value of {f.TypeName ?? "the enum"}. Values: {(e == null ? "" : string.Join(", ", e.Values.Select(x => x.Name)))}");
                    ProtoWire.Varint(unchecked((ulong)(long)n), o);
                }
                else ProtoWire.Varint(unchecked((ulong)Int(v, path, int.MinValue, int.MaxValue)), o);
                break;
            }
            case ProtoKind.int32: ProtoWire.Varint(unchecked((ulong)Int(v, path, int.MinValue, int.MaxValue)), o); break;
            case ProtoKind.int64: ProtoWire.Varint(unchecked((ulong)Int(v, path, long.MinValue, long.MaxValue)), o); break;
            case ProtoKind.uint32: ProtoWire.Varint(UInt(v, path, uint.MaxValue), o); break;
            case ProtoKind.uint64: ProtoWire.Varint(UInt(v, path, ulong.MaxValue), o); break;
            case ProtoKind.sint32: ProtoWire.Varint(ProtoWire.Zigzag32((int)Int(v, path, int.MinValue, int.MaxValue)), o); break;
            case ProtoKind.sint64: ProtoWire.Varint(ProtoWire.Zigzag64(Int(v, path, long.MinValue, long.MaxValue)), o); break;
            case ProtoKind.fixed32: Le32((uint)UInt(v, path, uint.MaxValue), o); break;
            case ProtoKind.sfixed32: Le32(unchecked((uint)(int)Int(v, path, int.MinValue, int.MaxValue)), o); break;
            case ProtoKind.fixed64: Le64(UInt(v, path, ulong.MaxValue), o); break;
            case ProtoKind.sfixed64: Le64(unchecked((ulong)Int(v, path, long.MinValue, long.MaxValue)), o); break;
            case ProtoKind.@float: Le32(BitConverter.SingleToUInt32Bits((float)Double(v, path)), o); break;
            case ProtoKind.@double: Le64(BitConverter.DoubleToUInt64Bits(Double(v, path)), o); break;
            default: throw new GrpcException($"{path}: {f.KindName} can't be packed");
        }
    }

    static void Le32(uint v, List<byte> o) { for (var k = 0; k < 4; k++) o.Add((byte)(v >> (8 * k))); }
    static void Le64(ulong v, List<byte> o) { for (var k = 0; k < 8; k++) o.Add((byte)(v >> (8 * k))); }

    static long Int(KeyValue v, string path, long min, long max)
    {
        long? r = null;
        if (v.Str is { } s && !v.IsNumber)
        {
            var t = s.Trim();
            if (long.TryParse(t, NumberStyles.AllowLeadingSign, Inv, out var l)) r = l;
            else if (double.TryParse(t, NumberStyles.Float, Inv, out var d) && Math.Round(d) == d && Math.Abs(d) < 9.2e18) r = (long)d;
        }
        else if (v.E is { ValueKind: JsonValueKind.Number } e)
        {
            if (e.TryGetInt64(out var l)) r = l;
            else if (e.TryGetDouble(out var d) && Math.Round(d) == d && Math.Abs(d) < 9.2e18) r = (long)d;
        }
        if (r is not { } x) throw new GrpcException($"{path} must be a whole number");
        if (x < min || x > max) throw new GrpcException($"{path}: {x} is out of range");
        return x;
    }

    static ulong UInt(KeyValue v, string path, ulong max)
    {
        ulong? r = null;
        if (v.Str is { } s && !v.IsNumber) { if (ulong.TryParse(s.Trim(), NumberStyles.None, Inv, out var u)) r = u; }
        else if (v.E is { ValueKind: JsonValueKind.Number } e)
        {
            if (e.TryGetUInt64(out var u)) r = u;
            else if (e.TryGetDouble(out var d) && d >= 0 && Math.Round(d) == d && d < 1.8e19) r = (ulong)d;
        }
        if (r is not { } x) throw new GrpcException($"{path} must be a whole number ≥ 0");
        if (x > max) throw new GrpcException($"{path}: {x} is out of range");
        return x;
    }

    static double Double(KeyValue v, string path)
    {
        if (v.Str is { } s && !v.IsNumber)
        {
            switch (s)
            {
                case "NaN": return double.NaN;
                case "Infinity": return double.PositiveInfinity;
                case "-Infinity": return double.NegativeInfinity;
            }
            if (double.TryParse(s, NumberStyles.Float, Inv, out var d)) return d;
        }
        else if (v.E is { ValueKind: JsonValueKind.Number } e) return e.GetDouble();
        throw new GrpcException($"{path} must be a number");
    }

    static byte[] Base64(JsonElement v, string path)
    {
        if (v.ValueKind != JsonValueKind.String) throw new GrpcException($"{path} must be a base64 string");
        var s = v.GetString()!.Replace('-', '+').Replace('_', '/');
        while (s.Length % 4 != 0) s += "=";
        try { return Convert.FromBase64String(s); }
        catch (FormatException) { throw new GrpcException($"{path} is not valid base64"); }
    }

    // MARK: Well-known types, JSON → binary

    static readonly Dictionary<string, ProtoKind> Wrappers = new()
    {
        ["google.protobuf.DoubleValue"] = ProtoKind.@double, ["google.protobuf.FloatValue"] = ProtoKind.@float,
        ["google.protobuf.Int64Value"] = ProtoKind.int64, ["google.protobuf.UInt64Value"] = ProtoKind.uint64,
        ["google.protobuf.Int32Value"] = ProtoKind.int32, ["google.protobuf.UInt32Value"] = ProtoKind.uint32,
        ["google.protobuf.BoolValue"] = ProtoKind.@bool, ["google.protobuf.StringValue"] = ProtoKind.@string,
        ["google.protobuf.BytesValue"] = ProtoKind.bytes,
    };

    static bool IsWellKnownScalar(string t) => Wrappers.ContainsKey(t) || t is "google.protobuf.Timestamp" or "google.protobuf.Duration"
        or "google.protobuf.FieldMask" or "google.protobuf.Value" or "google.protobuf.Struct" or "google.protobuf.ListValue";

    static ProtoField ValueField(ProtoKind k) => new() { Name = "value", JsonName = "value", Number = 1, Label = ProtoLabel.optional, Kind = k };

    List<byte>? EncodeWellKnown(JsonElement v, string type, string path)
    {
        var o = new List<byte>();
        switch (type)
        {
            case "google.protobuf.Timestamp":
            {
                if (v.ValueKind != JsonValueKind.String || ParseTimestamp(v.GetString()!) is not { } ts)
                    throw new GrpcException($"{Where(path, type)} must be an RFC 3339 time like \"2026-12-17T10:00:00Z\"");
                if (ts.Sec != 0) { ProtoWire.Tag(1, 0, o); ProtoWire.Varint(unchecked((ulong)ts.Sec), o); }
                if (ts.Nanos != 0) { ProtoWire.Tag(2, 0, o); ProtoWire.Varint(unchecked((ulong)(long)ts.Nanos), o); }
                return o;
            }
            case "google.protobuf.Duration":
            {
                var s = v.ValueKind == JsonValueKind.String ? v.GetString()! : "";
                if (!s.EndsWith('s') || !decimal.TryParse(s[..^1], NumberStyles.Float, Inv, out var dec))
                    throw new GrpcException($"{Where(path, type)} must be a duration like \"1.5s\"");
                var total = (double)dec;
                var sec = (long)total; var nanos = (int)Math.Round((total - sec) * 1e9);
                if (sec != 0) { ProtoWire.Tag(1, 0, o); ProtoWire.Varint(unchecked((ulong)sec), o); }
                if (nanos != 0) { ProtoWire.Tag(2, 0, o); ProtoWire.Varint(unchecked((ulong)(long)nanos), o); }
                return o;
            }
            case "google.protobuf.FieldMask":
            {
                if (v.ValueKind != JsonValueKind.String) throw new GrpcException($"{Where(path, type)} must be a string like \"a,b.c\"");
                foreach (var p in v.GetString()!.Split(',', StringSplitOptions.RemoveEmptyEntries))
                {
                    var snake = new StringBuilder();
                    foreach (var c in p) snake.Append(char.IsUpper(c) ? "_" + char.ToLowerInvariant(c) : c.ToString());
                    ProtoWire.Bytes(1, Encoding.UTF8.GetBytes(snake.ToString()), o);
                }
                return o;
            }
            case "google.protobuf.Empty":
                if (v.ValueKind != JsonValueKind.Object) throw new GrpcException($"{Where(path, type)} must be {{}}");
                return o;
            case "google.protobuf.Struct":
                if (v.ValueKind != JsonValueKind.Object) throw new GrpcException($"{Where(path, type)} must be a JSON object");
                foreach (var p in v.EnumerateObject().OrderBy(x => x.Name, StringComparer.Ordinal))
                {
                    var e = new List<byte>();
                    ProtoWire.Bytes(1, Encoding.UTF8.GetBytes(p.Name), e);
                    ProtoWire.Bytes(2, StructValue(p.Value, path + "." + p.Name), e);
                    ProtoWire.Bytes(1, e, o);
                }
                return o;
            case "google.protobuf.Value":
                return StructValue(v, path);
            case "google.protobuf.ListValue":
            {
                if (v.ValueKind != JsonValueKind.Array) throw new GrpcException($"{Where(path, type)} must be an array");
                var i = 0;
                foreach (var x in v.EnumerateArray()) ProtoWire.Bytes(1, StructValue(x, $"{path}[{i++}]"), o);
                return o;
            }
            case "google.protobuf.Any":
            {
                if (v.ValueKind != JsonValueKind.Object || !v.TryGetProperty("@type", out var tp) || tp.ValueKind != JsonValueKind.String)
                    throw new GrpcException($"{Where(path, type)} needs \"@type\": \"type.googleapis.com/<message>\"");
                var url = tp.GetString()!;
                var inner = url.Split('/').Last();
                if (!Schema.Messages.ContainsKey(inner)) throw new GrpcException($"{path}: unknown @type {inner} — load its .proto");
                List<byte> payload;
                if (IsWellKnownScalar(inner))
                {
                    payload = v.TryGetProperty("value", out var val) ? Encode(val, inner, path) : Encode(JsonDocument.Parse("null").RootElement, inner, path);
                }
                else
                {
                    using var rest = JsonDocument.Parse("{" + string.Join(",", v.EnumerateObject().Where(p => p.Name != "@type").Select(p => JsonSerializer.Serialize(p.Name) + ":" + p.Value.GetRawText())) + "}");
                    payload = Encode(rest.RootElement.Clone(), inner, path);
                }
                ProtoWire.Bytes(1, Encoding.UTF8.GetBytes(url), o);
                ProtoWire.Bytes(2, payload, o);
                return o;
            }
            default:
                if (Wrappers.TryGetValue(type, out var kind))
                {
                    if (v.ValueKind == JsonValueKind.Null) return o;
                    Single(ValueField(kind), v, path, o);
                    return o;
                }
                return null;
        }
    }

    List<byte> StructValue(JsonElement v, string path)
    {
        var o = new List<byte>();
        switch (v.ValueKind)
        {
            case JsonValueKind.Null: ProtoWire.Tag(1, 0, o); ProtoWire.Varint(0, o); break;
            case JsonValueKind.True or JsonValueKind.False: ProtoWire.Tag(4, 0, o); ProtoWire.Varint(v.ValueKind == JsonValueKind.True ? 1UL : 0, o); break;
            case JsonValueKind.Number: ProtoWire.Tag(2, 1, o); Le64(BitConverter.DoubleToUInt64Bits(v.GetDouble()), o); break;
            case JsonValueKind.String: ProtoWire.Bytes(3, Encoding.UTF8.GetBytes(v.GetString()!), o); break;
            case JsonValueKind.Object: ProtoWire.Bytes(5, EncodeWellKnown(v, "google.protobuf.Struct", path)!, o); break;
            case JsonValueKind.Array: ProtoWire.Bytes(6, EncodeWellKnown(v, "google.protobuf.ListValue", path)!, o); break;
            default: throw new GrpcException($"{path}: unsupported JSON value");
        }
        return o;
    }

    public static (long Sec, int Nanos)? ParseTimestamp(string s)
    {
        var main = s; var nanos = 0;
        var dot = s.IndexOf('.');
        if (dot >= 0)
        {
            var end = s.IndexOfAny(new[] { 'Z', '+', '-' }, dot);
            if (end < 0) return null;
            var frac = s[(dot + 1)..end];
            if (frac.Length == 0 || frac.Length > 9 || !frac.All(char.IsDigit)) return null;
            nanos = int.Parse(frac.PadRight(9, '0'), Inv);
            main = s[..dot] + s[end..];
        }
        if (!DateTimeOffset.TryParseExact(main, new[] { "yyyy-MM-dd'T'HH:mm:ssK", "yyyy-MM-dd'T'HH:mm:ss'Z'" }, Inv,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var d)) return null;
        return (d.ToUnixTimeSeconds(), nanos);
    }

    // MARK: Binary → JSON (pretty, fields in declaration order, defaults included)

    public string Decode(byte[] data, string type) => JsonText.Render(DecodeValue(data, type), 0);

    public JsonText DecodeValue(byte[] data, string type)
    {
        if (DecodeWellKnown(data, type) is { } wkt) return wkt;
        var m = Message(type);
        var values = new Dictionary<int, List<object>>();
        void Add(int n, object v) { if (!values.TryGetValue(n, out var l)) values[n] = l = new(); l.Add(v); }
        var r = new ProtoWire.Reader(data);
        while (!r.AtEnd)
        {
            var (num, wire) = r.Tag();
            var f = m.Field(num);
            if (f == null) { r.Skip(wire, num); continue; }
            if ((f.Packed || (f.IsRepeated && f.Packable)) && wire == 2)
            {
                var p = new ProtoWire.Reader(r.LengthDelimited());
                while (!p.AtEnd) Add(num, ReadScalar(f, p));
                continue;
            }
            switch (wire)
            {
                case 2 when f.Kind is ProtoKind.message or ProtoKind.@string or ProtoKind.bytes: Add(num, r.LengthDelimited()); break;
                case 0 or 1 or 5: Add(num, ReadScalar(f, r)); break;
                default: r.Skip(wire, num); break;
            }
        }
        var obj = new List<(string, JsonText)>();
        foreach (var f in m.Fields)
        {
            var raw = values.GetValueOrDefault(f.Number) ?? new List<object>();
            if (f.IsRepeated && f.TypeName is { } et && Schema.Messages.TryGetValue(et, out var entry) && entry.IsMapEntry)
            {
                var pairs = new List<(string, JsonText)>();
                foreach (var e in raw.OfType<byte[]>())
                {
                    var keyText = ""; JsonText? value = null;
                    var er = new ProtoWire.Reader(e);
                    while (!er.AtEnd)
                    {
                        var (n, w) = er.Tag();
                        if (n == 1)
                        {
                            var kf = entry.Fields[0];
                            object kv = kf.Kind == ProtoKind.@string ? er.LengthDelimited() : ReadScalar(kf, er);
                            keyText = KeyString(Render(kf, kv));
                        }
                        else if (n == 2)
                        {
                            var vf = entry.Fields[1];
                            object vv = w == 2 ? er.LengthDelimited() : ReadScalar(vf, er);
                            value = Render(vf, vv);
                        }
                        else er.Skip(w, n);
                    }
                    pairs.Add((keyText, value ?? DefaultValue(entry.Fields[1])));
                }
                obj.Add((f.JsonName, new JsonText.Obj(pairs)));
            }
            else if (f.IsRepeated) obj.Add((f.JsonName, new JsonText.Arr(raw.Select(x => Render(f, x)).ToList())));
            else if (raw.Count > 0)
            {
                var v = raw[^1];
                if (f.Kind == ProtoKind.message && raw.Count > 1) v = raw.OfType<byte[]>().SelectMany(x => x).ToArray();   // repeated occurrences merge
                obj.Add((f.JsonName, Render(f, v)));
            }
            else if (f.Oneof == null) obj.Add((f.JsonName, DefaultValue(f)));   // absent oneof members / proto3 optional stay out
        }
        return new JsonText.Obj(obj);
    }

    static string KeyString(JsonText v) => v switch { JsonText.Str s => s.Value, JsonText.Raw r => r.Value, _ => "" };

    static object ReadScalar(ProtoField f, ProtoWire.Reader r) => f.Kind switch
    {
        ProtoKind.@double or ProtoKind.fixed64 or ProtoKind.sfixed64 => r.Fixed64(),
        ProtoKind.@float or ProtoKind.fixed32 or ProtoKind.sfixed32 => r.Fixed32(),
        ProtoKind.@string or ProtoKind.bytes or ProtoKind.message or ProtoKind.group => r.LengthDelimited(),
        _ => r.Varint(),
    };

    static ulong U64(object v) => v is ulong u ? u : 0;
    static uint U32(object v) => v is uint u ? u : 0;

    JsonText Render(ProtoField f, object v)
    {
        switch (f.Kind)
        {
            case ProtoKind.message or ProtoKind.group: return DecodeValue(v as byte[] ?? Array.Empty<byte>(), f.TypeName ?? "");
            case ProtoKind.@string: return new JsonText.Str(Encoding.UTF8.GetString(v as byte[] ?? Array.Empty<byte>()));
            case ProtoKind.bytes: return new JsonText.Str(Convert.ToBase64String(v as byte[] ?? Array.Empty<byte>()));
            case ProtoKind.@bool: return new JsonText.Raw(U64(v) != 0 ? "true" : "false");
            case ProtoKind.@enum:
            {
                var n = unchecked((int)(long)U64(v));
                if (Schema.Enums.TryGetValue(f.TypeName ?? "", out var e) && e.NameOf(n) is { } name) return new JsonText.Str(name);
                return new JsonText.Raw(n.ToString(Inv));
            }
            case ProtoKind.int32: return new JsonText.Raw(unchecked((int)(long)U64(v)).ToString(Inv));
            case ProtoKind.uint32: return new JsonText.Raw(unchecked((uint)U64(v)).ToString(Inv));
            case ProtoKind.int64: return new JsonText.Str(unchecked((long)U64(v)).ToString(Inv));
            case ProtoKind.uint64: return new JsonText.Str(U64(v).ToString(Inv));
            case ProtoKind.sint32: return new JsonText.Raw(unchecked((int)ProtoWire.Unzigzag(U64(v))).ToString(Inv));
            case ProtoKind.sint64: return new JsonText.Str(ProtoWire.Unzigzag(U64(v)).ToString(Inv));
            case ProtoKind.fixed32: return new JsonText.Raw(U32(v).ToString(Inv));
            case ProtoKind.sfixed32: return new JsonText.Raw(unchecked((int)U32(v)).ToString(Inv));
            case ProtoKind.fixed64: return new JsonText.Str(U64(v).ToString(Inv));
            case ProtoKind.sfixed64: return new JsonText.Str(unchecked((long)U64(v)).ToString(Inv));
            case ProtoKind.@float: return Number(BitConverter.UInt32BitsToSingle(U32(v)), true);
            default: return Number(BitConverter.UInt64BitsToDouble(U64(v)), false);
        }
    }

    static JsonText Number(double d, bool isFloat)
    {
        if (double.IsNaN(d)) return new JsonText.Str("NaN");
        if (double.IsInfinity(d)) return new JsonText.Str(d > 0 ? "Infinity" : "-Infinity");
        if (Math.Round(d) == d && Math.Abs(d) < 1e15) return new JsonText.Raw(((long)d).ToString(Inv));
        return new JsonText.Raw((isFloat ? ((float)d).ToString("R", Inv) : d.ToString("R", Inv)).ToLowerInvariant());
    }

    JsonText DefaultValue(ProtoField f)
    {
        if (f.IsRepeated)
            return f.TypeName is { } t && Schema.Messages.TryGetValue(t, out var m) && m.IsMapEntry ? new JsonText.Obj(new()) : new JsonText.Arr(new());
        return f.Kind switch
        {
            ProtoKind.message or ProtoKind.group => new JsonText.Raw("null"),
            ProtoKind.@string or ProtoKind.bytes => new JsonText.Str(""),
            ProtoKind.@bool => new JsonText.Raw("false"),
            ProtoKind.@enum => new JsonText.Str(Schema.Enums.TryGetValue(f.TypeName ?? "", out var e) && e.Values.Count > 0 ? e.Values[0].Name : "0"),
            ProtoKind.int64 or ProtoKind.uint64 or ProtoKind.sint64 or ProtoKind.fixed64 or ProtoKind.sfixed64 => new JsonText.Str("0"),
            _ => new JsonText.Raw("0"),
        };
    }

    static Dictionary<int, List<object>> Fields(byte[] d)
    {
        var r = new ProtoWire.Reader(d);
        var o = new Dictionary<int, List<object>>();
        void Add(int n, object v) { if (!o.TryGetValue(n, out var l)) o[n] = l = new(); l.Add(v); }
        while (!r.AtEnd)
        {
            var (n, w) = r.Tag();
            switch (w)
            {
                case 0: Add(n, r.Varint()); break;
                case 1: Add(n, r.Fixed64()); break;
                case 2: Add(n, r.LengthDelimited()); break;
                case 5: Add(n, r.Fixed32()); break;
                default: r.Skip(w, n); break;
            }
        }
        return o;
    }
    static object? Last(Dictionary<int, List<object>> f, int n) => f.TryGetValue(n, out var l) && l.Count > 0 ? l[^1] : null;

    static string Frac(int nanos)
    {
        var frac = Math.Abs(nanos).ToString("D9", Inv);
        while (frac.EndsWith("000")) frac = frac[..^3];
        return frac;
    }

    JsonText? DecodeWellKnown(byte[] d, string type)
    {
        switch (type)
        {
            case "google.protobuf.Timestamp":
            {
                var f = Fields(d);
                var sec = unchecked((long)(Last(f, 1) is ulong a ? a : 0)); var nanos = unchecked((int)(long)(Last(f, 2) is ulong b ? b : 0));
                var s = DateTimeOffset.FromUnixTimeSeconds(sec).UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", Inv);
                if (nanos != 0) s = s[..^1] + "." + Frac(nanos) + "Z";
                return new JsonText.Str(s);
            }
            case "google.protobuf.Duration":
            {
                var f = Fields(d);
                var sec = unchecked((long)(Last(f, 1) is ulong a ? a : 0)); var nanos = unchecked((int)(long)(Last(f, 2) is ulong b ? b : 0));
                if (nanos == 0) return new JsonText.Str($"{sec}s");
                return new JsonText.Str($"{(sec == 0 && nanos < 0 ? "-" : "")}{sec}.{Frac(nanos)}s");
            }
            case "google.protobuf.Empty": return new JsonText.Obj(new());
            case "google.protobuf.FieldMask":
            {
                var f = Fields(d);
                var paths = (f.GetValueOrDefault(1) ?? new()).OfType<byte[]>().Select(x => ProtoField.ToJsonName(Encoding.UTF8.GetString(x)));
                return new JsonText.Str(string.Join(",", paths));
            }
            case "google.protobuf.Struct":
            {
                var f = Fields(d);
                var pairs = new List<(string, JsonText)>();
                foreach (var e in (f.GetValueOrDefault(1) ?? new()).OfType<byte[]>())
                {
                    var r = new ProtoWire.Reader(e);
                    var k = ""; JsonText v = new JsonText.Raw("null");
                    while (!r.AtEnd)
                    {
                        var (n, w) = r.Tag();
                        if (n == 1) k = Encoding.UTF8.GetString(r.LengthDelimited());
                        else if (n == 2) v = DecodeWellKnown(r.LengthDelimited(), "google.protobuf.Value") ?? new JsonText.Raw("null");
                        else r.Skip(w, n);
                    }
                    pairs.Add((k, v));
                }
                return new JsonText.Obj(pairs.OrderBy(p => p.Item1, StringComparer.Ordinal).ToList());
            }
            case "google.protobuf.ListValue":
            {
                var f = Fields(d);
                return new JsonText.Arr((f.GetValueOrDefault(1) ?? new()).OfType<byte[]>().Select(x => DecodeWellKnown(x, "google.protobuf.Value") ?? new JsonText.Raw("null")).ToList());
            }
            case "google.protobuf.Value":
            {
                var f = Fields(d);
                if (f.ContainsKey(1)) return new JsonText.Raw("null");
                if (Last(f, 2) is ulong n) return Number(BitConverter.UInt64BitsToDouble(n), false);
                if (Last(f, 3) is byte[] s) return new JsonText.Str(Encoding.UTF8.GetString(s));
                if (Last(f, 4) is ulong b) return new JsonText.Raw(b != 0 ? "true" : "false");
                if (Last(f, 5) is byte[] st) return DecodeWellKnown(st, "google.protobuf.Struct");
                if (Last(f, 6) is byte[] l) return DecodeWellKnown(l, "google.protobuf.ListValue");
                return new JsonText.Raw("null");
            }
            case "google.protobuf.Any":
            {
                var f = Fields(d);
                var url = Encoding.UTF8.GetString(Last(f, 1) as byte[] ?? Array.Empty<byte>());
                var inner = url.Split('/').Last();
                var payload = Last(f, 2) as byte[] ?? Array.Empty<byte>();
                if (!Schema.Messages.ContainsKey(inner))
                    return new JsonText.Obj(new() { ("@type", new JsonText.Str(url)), ("value", new JsonText.Str(Convert.ToBase64String(payload))) });
                var v = DecodeValue(payload, inner);
                if (IsWellKnownScalar(inner)) return new JsonText.Obj(new() { ("@type", new JsonText.Str(url)), ("value", v) });
                if (v is JsonText.Obj o) return new JsonText.Obj(new List<(string, JsonText)> { ("@type", new JsonText.Str(url)) }.Concat(o.Pairs).ToList());
                return v;
            }
            default:
                if (Wrappers.TryGetValue(type, out var kind))
                {
                    var f = ValueField(kind);
                    var r = new ProtoWire.Reader(d);
                    object? v = null;
                    while (!r.AtEnd)
                    {
                        var (n, w) = r.Tag();
                        if (n == 1) v = ReadScalar(f, r); else r.Skip(w, n);
                    }
                    return v == null ? DefaultValue(f) : Render(f, v);
                }
                return null;
        }
    }

    // MARK: Example message

    /// A JSON message with every field filled with a sample value — the starting point in the editor.
    public string Example(string type) => JsonText.Render(ExampleValue(type, 0), 0);

    JsonText ExampleValue(string type, int depth)
    {
        switch (type)
        {
            case "google.protobuf.Timestamp": return new JsonText.Str("2026-01-01T00:00:00Z");
            case "google.protobuf.Duration": return new JsonText.Str("1s");
            case "google.protobuf.Empty": return new JsonText.Obj(new());
            case "google.protobuf.FieldMask": return new JsonText.Str("");
            case "google.protobuf.Struct": return new JsonText.Obj(new());
            case "google.protobuf.Value": return new JsonText.Raw("null");
            case "google.protobuf.ListValue": return new JsonText.Arr(new());
            case "google.protobuf.Any": return new JsonText.Obj(new() { ("@type", new JsonText.Str("type.googleapis.com/")) });
        }
        if (Wrappers.TryGetValue(type, out var k)) return Sample(new ProtoField { Name = "v", JsonName = "v", Number = 1, Kind = k }, depth);
        if (!Schema.Messages.TryGetValue(type, out var m)) return new JsonText.Obj(new());
        var pairs = new List<(string, JsonText)>();
        var usedOneof = new HashSet<int>();
        foreach (var f in m.Fields)
        {
            if (f.Oneof is { } o && !f.Proto3Optional) { if (!usedOneof.Add(o)) continue; }
            if (f.IsRepeated && f.TypeName is { } t && Schema.Messages.TryGetValue(t, out var e) && e.IsMapEntry)
                pairs.Add((f.JsonName, new JsonText.Obj(new() { (KeyString(Sample(e.Fields[0], depth)), Sample(e.Fields[1], depth)) })));
            else if (f.IsRepeated) pairs.Add((f.JsonName, new JsonText.Arr(new() { Sample(f, depth) })));
            else pairs.Add((f.JsonName, Sample(f, depth)));
        }
        return new JsonText.Obj(pairs);
    }

    JsonText Sample(ProtoField f, int depth)
    {
        switch (f.Kind)
        {
            case ProtoKind.message or ProtoKind.group: return depth > 3 ? new JsonText.Obj(new()) : ExampleValue(f.TypeName ?? "", depth + 1);
            case ProtoKind.@string: return new JsonText.Str(f.Name == "key" ? "key" : "");
            case ProtoKind.bytes: return new JsonText.Str("");
            case ProtoKind.@bool: return new JsonText.Raw("false");
            case ProtoKind.@enum:
            {
                Schema.Enums.TryGetValue(f.TypeName ?? "", out var e);
                var pick = e?.Values.FirstOrDefault(v => v.Number != 0).Name ?? (e?.Values.Count > 0 ? e.Values[0].Name : null);
                return new JsonText.Str(pick ?? "");
            }
            case ProtoKind.int64 or ProtoKind.uint64 or ProtoKind.sint64 or ProtoKind.fixed64 or ProtoKind.sfixed64: return new JsonText.Str("0");
            default: return new JsonText.Raw("0");
        }
    }
}

/// JSON with key order kept, rendered with two-space indents (same text as the Mac).
public abstract record JsonText
{
    public sealed record Obj(List<(string Key, JsonText Value)> Pairs) : JsonText;
    public sealed record Arr(List<JsonText> Items) : JsonText;
    public sealed record Str(string Value) : JsonText;
    /// A number, true/false or null, written as is.
    public sealed record Raw(string Value) : JsonText;

    public static string Render(JsonText v, int indent)
    {
        var pad = new string(' ', (indent + 1) * 2);
        var end = new string(' ', indent * 2);
        switch (v)
        {
            case Raw r: return r.Value;
            case Str s: return Quote(s.Value);
            case Arr a:
                if (a.Items.Count == 0) return "[]";
                return "[\n" + string.Join(",\n", a.Items.Select(x => pad + Render(x, indent + 1))) + "\n" + end + "]";
            case Obj o:
                if (o.Pairs.Count == 0) return "{}";
                return "{\n" + string.Join(",\n", o.Pairs.Select(p => pad + Quote(p.Key) + ": " + Render(p.Value, indent + 1))) + "\n" + end + "}";
            default: return "null";
        }
    }

    public static string Quote(string s)
    {
        var sb = new StringBuilder("\"");
        foreach (var r in s.EnumerateRunes())
        {
            switch (r.Value)
            {
                case '"': sb.Append("\\\""); break;
                case '\\': sb.Append("\\\\"); break;
                case '\n': sb.Append("\\n"); break;
                case '\r': sb.Append("\\r"); break;
                case '\t': sb.Append("\\t"); break;
                default:
                    if (r.Value < 0x20) sb.Append($"\\u{r.Value:x4}"); else sb.Append(r.ToString());
                    break;
            }
        }
        return sb.Append('"').ToString();
    }
}
