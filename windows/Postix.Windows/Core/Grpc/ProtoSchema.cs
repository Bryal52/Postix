using System.Text;

namespace Postix.Core.Grpc;

/// Message, enum and service definitions — from .proto files or from server reflection (same as the Mac's ProtoSchema).
public sealed class ProtoSchema
{
    public Dictionary<string, ProtoMessage> Messages { get; } = new();
    public Dictionary<string, ProtoEnum> Enums { get; } = new();
    public List<ProtoService> Services { get; } = new();
    public List<string> Files { get; } = new();
    /// Non-fatal problems: imports that could not be found.
    public List<string> Warnings { get; } = new();

    public IEnumerable<ProtoMethod> Methods => Services.SelectMany(s => s.Methods);

    public ProtoMethod? Method(string path)
    {
        var p = path.StartsWith('/') ? path[1..] : path;
        return Methods.FirstOrDefault(m => m.Path == p);
    }
}

public sealed class ProtoMessage
{
    public string FullName = "";
    public List<ProtoField> Fields = new();
    public List<string> Oneofs = new();
    public bool IsMapEntry;
    public ProtoField? Field(int number) => Fields.FirstOrDefault(f => f.Number == number);
    /// By proto name or JSON name, as the JSON mapping accepts both.
    public ProtoField? Field(string name) => Fields.FirstOrDefault(f => f.JsonName == name) ?? Fields.FirstOrDefault(f => f.Name == name);
}

public enum ProtoLabel { optional, required, repeated }
public enum ProtoKind { @double, @float, int64, uint64, int32, fixed64, fixed32, @bool, @string, group, message, bytes, uint32, @enum, sfixed32, sfixed64, sint32, sint64 }

public sealed class ProtoField
{
    public string Name = "";
    public string JsonName = "";
    public int Number;
    public ProtoLabel Label;
    public ProtoKind Kind;
    /// Message or enum full name (no leading dot).
    public string? TypeName;
    public int? Oneof;
    /// `optional` in proto3: present-or-not, never a real oneof to the user.
    public bool Proto3Optional;
    public bool Packed;

    public bool IsRepeated => Label == ProtoLabel.repeated;
    public bool Packable => Kind is not (ProtoKind.@string or ProtoKind.bytes or ProtoKind.message or ProtoKind.group);
    public string KindName => Kind == ProtoKind.@enum ? "enum" : Kind.ToString();

    public static string ToJsonName(string name)
    {
        var sb = new StringBuilder();
        var up = false;
        foreach (var c in name)
        {
            if (c == '_') { up = true; continue; }
            sb.Append(up ? char.ToUpperInvariant(c) : c);
            up = false;
        }
        return sb.ToString();
    }
}

public sealed class ProtoEnum
{
    public string FullName = "";
    public List<(string Name, int Number)> Values = new();
    public string? NameOf(int n) => Values.Where(v => v.Number == n).Select(v => v.Name).FirstOrDefault();
    public int? NumberOf(string s) => Values.Where(v => v.Name == s).Select(v => (int?)v.Number).FirstOrDefault();
}

public sealed class ProtoService
{
    public string FullName = "";
    public List<ProtoMethod> Methods = new();
}

public sealed record ProtoMethod(string Service, string Name, string Input, string Output, bool ClientStreaming, bool ServerStreaming)
{
    /// "postix.test.Payments/Transfer" — the HTTP/2 path without the leading slash.
    public string Path => $"{Service}/{Name}";
    public string Kind => (ClientStreaming, ServerStreaming) switch
    {
        (false, false) => "Unary",
        (false, true) => "Server streaming",
        (true, false) => "Client streaming",
        _ => "Bidirectional streaming",
    };
}

public sealed class GrpcException(string message) : Exception(message);

/// Protobuf binary encoding primitives.
public static class ProtoWire
{
    public static void Varint(ulong v, List<byte> o)
    {
        while (v >= 0x80) { o.Add((byte)(v & 0x7F | 0x80)); v >>= 7; }
        o.Add((byte)v);
    }
    public static void Tag(int field, int wire, List<byte> o) => Varint((ulong)(field << 3 | wire), o);
    public static void Bytes(int field, IReadOnlyCollection<byte> b, List<byte> o)
    {
        Tag(field, 2, o); Varint((ulong)b.Count, o); o.AddRange(b);
    }
    public static ulong Zigzag32(int v) => (uint)((v << 1) ^ (v >> 31));
    public static ulong Zigzag64(long v) => (ulong)((v << 1) ^ (v >> 63));
    public static long Unzigzag(ulong v) => (long)(v >> 1) ^ -(long)(v & 1);

    /// Reads one buffer field by field.
    public sealed class Reader(byte[] b)
    {
        int i;
        public bool AtEnd => i >= b.Length;

        public ulong Varint()
        {
            ulong v = 0; int shift = 0;
            while (true)
            {
                if (i >= b.Length) throw new GrpcException("Malformed protobuf: truncated varint");
                var c = b[i++];
                if (shift >= 64) throw new GrpcException("Malformed protobuf: varint too long");
                v |= (ulong)(c & 0x7F) << shift;
                if ((c & 0x80) == 0) return v;
                shift += 7;
            }
        }
        public uint Fixed32()
        {
            if (i + 4 > b.Length) throw new GrpcException("Malformed protobuf: truncated fixed32");
            var v = (uint)(b[i] | b[i + 1] << 8 | b[i + 2] << 16 | b[i + 3] << 24);
            i += 4;
            return v;
        }
        public ulong Fixed64() { ulong lo = Fixed32(), hi = Fixed32(); return lo | hi << 32; }
        public byte[] LengthDelimited()
        {
            var n = (long)Varint();
            if (n < 0 || i + n > b.Length) throw new GrpcException("Malformed protobuf: truncated length-delimited field");
            var r = b[i..(i + (int)n)];
            i += (int)n;
            return r;
        }
        public (int Field, int Wire) Tag() { var t = Varint(); return ((int)(t >> 3), (int)(t & 7)); }
        public void Skip(int wire, int field)
        {
            switch (wire)
            {
                case 0: Varint(); break;
                case 1: Fixed64(); break;
                case 2: LengthDelimited(); break;
                case 5: Fixed32(); break;
                case 3:
                    while (true)
                    {
                        var (f, w) = Tag();
                        if (w == 4) { if (f == field) return; throw new GrpcException("Malformed protobuf: unbalanced group"); }
                        Skip(w, f);
                    }
                default: throw new GrpcException($"Malformed protobuf: unknown wire type {wire}");
            }
        }
    }

    public static string Utf8(byte[] b) => Encoding.UTF8.GetString(b);
}

/// FileDescriptorProto from reflection or a protoc descriptor set.
public static class ProtoDescriptors
{
    /// A FileDescriptorSet (`protoc --descriptor_set_out`, `.protoset`, `.pb`).
    public static ProtoSchema FromDescriptorSet(byte[] set)
    {
        var r = new ProtoWire.Reader(set);
        var files = new List<byte[]>();
        while (!r.AtEnd)
        {
            var (f, w) = r.Tag();
            if (f == 1 && w == 2) files.Add(r.LengthDelimited()); else r.Skip(w, f);
        }
        return FromFiles(files);
    }

    /// Serialized FileDescriptorProto messages (what server reflection sends).
    public static ProtoSchema FromFiles(IEnumerable<byte[]> files)
    {
        var s = new ProtoSchema();
        foreach (var d in files) File(d, s);
        return s;
    }

    static string Join(string scope, string name) => scope.Length == 0 ? name : scope + "." + name;
    static string Strip(string t) => t.StartsWith('.') ? t[1..] : t;

    static void File(byte[] d, ProtoSchema s)
    {
        var r = new ProtoWire.Reader(d);
        string name = "", pkg = "", syntax = "proto2";
        List<byte[]> msgs = new(), enums = new(), services = new();
        while (!r.AtEnd)
        {
            var (f, w) = r.Tag();
            switch ((f, w))
            {
                case (1, 2): name = ProtoWire.Utf8(r.LengthDelimited()); break;
                case (2, 2): pkg = ProtoWire.Utf8(r.LengthDelimited()); break;
                case (4, 2): msgs.Add(r.LengthDelimited()); break;
                case (5, 2): enums.Add(r.LengthDelimited()); break;
                case (6, 2): services.Add(r.LengthDelimited()); break;
                case (12, 2): syntax = ProtoWire.Utf8(r.LengthDelimited()); break;
                default: r.Skip(w, f); break;
            }
        }
        if (s.Files.Contains(name)) return;
        s.Files.Add(name);
        foreach (var m in msgs) Message(m, pkg, syntax == "proto3", s);
        foreach (var e in enums) Enumeration(e, pkg, s);
        foreach (var sv in services) Service(sv, pkg, s);
    }

    static void Message(byte[] d, string scope, bool proto3, ProtoSchema s)
    {
        var r = new ProtoWire.Reader(d);
        string name = "";
        List<byte[]> fields = new(), nested = new(), enums = new();
        var oneofs = new List<string>();
        var mapEntry = false;
        while (!r.AtEnd)
        {
            var (f, w) = r.Tag();
            switch ((f, w))
            {
                case (1, 2): name = ProtoWire.Utf8(r.LengthDelimited()); break;
                case (2, 2): fields.Add(r.LengthDelimited()); break;
                case (3, 2): nested.Add(r.LengthDelimited()); break;
                case (4, 2): enums.Add(r.LengthDelimited()); break;
                case (7, 2):
                {
                    var o = new ProtoWire.Reader(r.LengthDelimited());
                    while (!o.AtEnd) { var (of, ow) = o.Tag(); if (of == 7 && ow == 0) mapEntry = o.Varint() != 0; else o.Skip(ow, of); }
                    break;
                }
                case (8, 2):
                {
                    var o = new ProtoWire.Reader(r.LengthDelimited());
                    var n = "";
                    while (!o.AtEnd) { var (of, ow) = o.Tag(); if (of == 1 && ow == 2) n = ProtoWire.Utf8(o.LengthDelimited()); else o.Skip(ow, of); }
                    oneofs.Add(n);
                    break;
                }
                default: r.Skip(w, f); break;
            }
        }
        var full = Join(scope, name);
        var m = new ProtoMessage { FullName = full, Oneofs = oneofs, IsMapEntry = mapEntry };
        foreach (var fd in fields) m.Fields.Add(Field(fd, proto3));
        s.Messages[full] = m;
        foreach (var n in nested) Message(n, full, proto3, s);
        foreach (var e in enums) Enumeration(e, full, s);
    }

    static readonly Dictionary<int, ProtoKind> Kinds = new()
    {
        [1] = ProtoKind.@double, [2] = ProtoKind.@float, [3] = ProtoKind.int64, [4] = ProtoKind.uint64, [5] = ProtoKind.int32,
        [6] = ProtoKind.fixed64, [7] = ProtoKind.fixed32, [8] = ProtoKind.@bool, [9] = ProtoKind.@string, [10] = ProtoKind.group,
        [11] = ProtoKind.message, [12] = ProtoKind.bytes, [13] = ProtoKind.uint32, [14] = ProtoKind.@enum, [15] = ProtoKind.sfixed32,
        [16] = ProtoKind.sfixed64, [17] = ProtoKind.sint32, [18] = ProtoKind.sint64,
    };

    static ProtoField Field(byte[] d, bool proto3)
    {
        var r = new ProtoWire.Reader(d);
        string name = ""; string? json = null, typeName = null;
        int number = 0, label = 1, type = 9; int? oneof = null; bool p3opt = false; bool? packed = null;
        while (!r.AtEnd)
        {
            var (f, w) = r.Tag();
            switch ((f, w))
            {
                case (1, 2): name = ProtoWire.Utf8(r.LengthDelimited()); break;
                case (3, 0): number = (int)r.Varint(); break;
                case (4, 0): label = (int)r.Varint(); break;
                case (5, 0): type = (int)r.Varint(); break;
                case (6, 2): typeName = Strip(ProtoWire.Utf8(r.LengthDelimited())); break;
                case (8, 2):
                {
                    var o = new ProtoWire.Reader(r.LengthDelimited());
                    while (!o.AtEnd) { var (of, ow) = o.Tag(); if (of == 2 && ow == 0) packed = o.Varint() != 0; else o.Skip(ow, of); }
                    break;
                }
                case (9, 0): oneof = (int)r.Varint(); break;
                case (10, 2): json = ProtoWire.Utf8(r.LengthDelimited()); break;
                case (17, 0): p3opt = r.Varint() != 0; break;
                default: r.Skip(w, f); break;
            }
        }
        if (!Kinds.TryGetValue(type, out var kind)) throw new GrpcException($"Unknown field type {type} for {name}");
        var lab = label == 3 ? ProtoLabel.repeated : label == 2 ? ProtoLabel.required : ProtoLabel.optional;
        var pf = new ProtoField { Name = name, JsonName = json ?? ProtoField.ToJsonName(name), Number = number, Label = lab, Kind = kind, TypeName = typeName, Oneof = oneof, Proto3Optional = p3opt };
        pf.Packed = lab == ProtoLabel.repeated && pf.Packable && (packed ?? proto3);
        return pf;
    }

    static void Enumeration(byte[] d, string scope, ProtoSchema s)
    {
        var r = new ProtoWire.Reader(d);
        var name = "";
        var values = new List<(string, int)>();
        while (!r.AtEnd)
        {
            var (f, w) = r.Tag();
            if ((f, w) == (1, 2)) name = ProtoWire.Utf8(r.LengthDelimited());
            else if ((f, w) == (2, 2))
            {
                var v = new ProtoWire.Reader(r.LengthDelimited());
                string vn = ""; int num = 0;
                while (!v.AtEnd)
                {
                    var (vf, vw) = v.Tag();
                    if ((vf, vw) == (1, 2)) vn = ProtoWire.Utf8(v.LengthDelimited());
                    else if ((vf, vw) == (2, 0)) num = unchecked((int)(long)v.Varint());
                    else v.Skip(vw, vf);
                }
                values.Add((vn, num));
            }
            else r.Skip(w, f);
        }
        var full = Join(scope, name);
        s.Enums[full] = new ProtoEnum { FullName = full, Values = values };
    }

    static void Service(byte[] d, string scope, ProtoSchema s)
    {
        var r = new ProtoWire.Reader(d);
        var name = "";
        var methods = new List<byte[]>();
        while (!r.AtEnd)
        {
            var (f, w) = r.Tag();
            if ((f, w) == (1, 2)) name = ProtoWire.Utf8(r.LengthDelimited());
            else if ((f, w) == (2, 2)) methods.Add(r.LengthDelimited());
            else r.Skip(w, f);
        }
        var full = Join(scope, name);
        var svc = new ProtoService { FullName = full };
        foreach (var md in methods)
        {
            var m = new ProtoWire.Reader(md);
            string mn = "", input = "", output = ""; bool cs = false, ss = false;
            while (!m.AtEnd)
            {
                var (f, w) = m.Tag();
                switch ((f, w))
                {
                    case (1, 2): mn = ProtoWire.Utf8(m.LengthDelimited()); break;
                    case (2, 2): input = Strip(ProtoWire.Utf8(m.LengthDelimited())); break;
                    case (3, 2): output = Strip(ProtoWire.Utf8(m.LengthDelimited())); break;
                    case (5, 0): cs = m.Varint() != 0; break;
                    case (6, 0): ss = m.Varint() != 0; break;
                    default: m.Skip(w, f); break;
                }
            }
            svc.Methods.Add(new ProtoMethod(full, mn, input, output, cs, ss));
        }
        s.Services.Add(svc);
    }
}
