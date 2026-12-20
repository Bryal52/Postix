using System.Globalization;
using System.Text;

namespace Postix.Core.Grpc;

/// Reads .proto source (proto2 / proto3) into a ProtoSchema — the Mac's ProtoParser, line for line in behavior.
/// Options are read only where they change the wire format or JSON names (packed, json_name); the rest is skipped.
public static class ProtoParser
{
    /// Loads `file` and everything it imports: next to the file, then in `importPaths`, then the built-in
    /// well-known types. A missing import is a warning (many only bring options), not an error.
    public static ProtoSchema Load(string file, IEnumerable<string>? importPaths = null)
    {
        var roots = new List<string> { Path.GetDirectoryName(Path.GetFullPath(file)) ?? "." };
        roots.AddRange(importPaths ?? Array.Empty<string>());
        return Load(Path.GetFileName(file), System.IO.File.ReadAllText(file), name =>
        {
            foreach (var r in roots)
            {
                var p = Path.Combine(r, name);
                if (System.IO.File.Exists(p)) return System.IO.File.ReadAllText(p);
            }
            return null;
        });
    }

    /// The same from text, with a resolver for imports (tests, pasted .proto).
    public static ProtoSchema Load(string main, string source, Func<string, string?>? resolve = null)
    {
        var parsed = new List<ParsedFile>();
        var warnings = new List<string>();
        var queue = new Queue<(string, string)>();
        queue.Enqueue((main, source));
        var seen = new HashSet<string> { main };
        while (queue.Count > 0)
        {
            var (name, src) = queue.Dequeue();
            var f = new Parser(name, src).ParseFile();
            parsed.Add(f);
            foreach (var imp in f.Imports)
            {
                if (!seen.Add(imp)) continue;
                var s = resolve?.Invoke(imp) ?? (WellKnown.TryGetValue(imp, out var wk) ? wk : null);
                if (s != null) queue.Enqueue((imp, s)); else warnings.Add($"Import not found: {imp}");
            }
        }
        var schema = Link(parsed);
        schema.Warnings.AddRange(warnings);
        return schema;
    }

    // MARK: Parse tree

    sealed class ParsedFile(string name)
    {
        public string Name = name;
        public string Package = "";
        public bool Proto3;
        public List<string> Imports = new();
        public List<PMessage> Messages = new();
        public List<PEnum> Enums = new();
        public List<PService> Services = new();
    }
    sealed class PMessage(string name)
    {
        public string Name = name;
        public List<PField> Fields = new();
        public List<PMessage> Nested = new();
        public List<PEnum> Enums = new();
        public List<string> Oneofs = new();
        public bool IsMapEntry;
    }
    sealed class PField
    {
        public string Name = "", Type = "";
        public int Number;
        public ProtoLabel Label;
        public int? Oneof;
        public bool Proto3Optional;
        public bool? Packed;
        public string? JsonName;
    }
    sealed class PEnum(string name) { public string Name = name; public List<(string Name, int Number)> Values = new(); }
    sealed class PService(string name) { public string Name = name; public List<(string Name, string Input, string Output, bool Cs, bool Ss)> Methods = new(); }

    // MARK: Tokens

    enum TK { Ident, Number, String, Symbol }
    readonly record struct Tok(TK Kind, string Text, int Line);

    sealed class Parser
    {
        readonly string name;
        readonly List<Tok> toks;
        int i;

        public Parser(string name, string source) { this.name = name; toks = Tokenize(source); }

        static List<Tok> Tokenize(string s)
        {
            var o = new List<Tok>();
            int i = 0, line = 1;
            bool IsIdent(char c) => char.IsLetterOrDigit(c) || c == '_' || c == '.';
            while (i < s.Length)
            {
                var c = s[i];
                if (c == '\n') { line++; i++; continue; }
                if (c == ' ' || c == '\t' || c == '\r' || char.IsWhiteSpace(c)) { i++; continue; }
                if (c == '/' && i + 1 < s.Length && s[i + 1] == '/') { while (i < s.Length && s[i] != '\n') i++; continue; }
                if (c == '/' && i + 1 < s.Length && s[i + 1] == '*')
                {
                    i += 2;
                    while (i + 1 < s.Length && !(s[i] == '*' && s[i + 1] == '/')) { if (s[i] == '\n') line++; i++; }
                    i += 2; continue;
                }
                if (c == '"' || c == '\'')
                {
                    var q = c; i++;
                    var sb = new StringBuilder();
                    while (i < s.Length && s[i] != q)
                    {
                        if (s[i] == '\\' && i + 1 < s.Length)
                        {
                            i++;
                            sb.Append(s[i] switch { 'n' => '\n', 't' => '\t', 'r' => '\r', var x => x });
                        }
                        else sb.Append(s[i]);
                        i++;
                    }
                    if (i >= s.Length) throw new GrpcException($"line {line}: unterminated string");
                    i++;
                    if (o.Count > 0 && o[^1].Kind == TK.String) o[^1] = o[^1] with { Text = o[^1].Text + sb };
                    else o.Add(new Tok(TK.String, sb.ToString(), line));
                    continue;
                }
                if (char.IsDigit(c) || (c == '-' && i + 1 < s.Length && char.IsDigit(s[i + 1])))
                {
                    var sb = new StringBuilder().Append(c); i++;
                    while (i < s.Length && (char.IsLetterOrDigit(s[i]) || s[i] == '.' || ((s[i] == '+' || s[i] == '-') && (sb[^1] == 'e' || sb[^1] == 'E'))))
                        sb.Append(s[i++]);
                    o.Add(new Tok(TK.Number, sb.ToString(), line)); continue;
                }
                if (char.IsLetter(c) || c == '_' || c == '.')
                {
                    var sb = new StringBuilder();
                    while (i < s.Length && IsIdent(s[i])) sb.Append(s[i++]);
                    o.Add(new Tok(TK.Ident, sb.ToString(), line)); continue;
                }
                o.Add(new Tok(TK.Symbol, c.ToString(), line)); i++;
            }
            return o;
        }

        int Line => i < toks.Count ? toks[i].Line : (toks.Count > 0 ? toks[^1].Line : 1);
        GrpcException Fail(string s) => new($"{name}, line {Line}: {s}");
        Tok? Peek => i < toks.Count ? toks[i] : null;

        Tok Next()
        {
            if (i >= toks.Count) throw Fail("unexpected end of file");
            return toks[i++];
        }
        string Ident()
        {
            var t = Next();
            if (t.Kind != TK.Ident) { i--; throw Fail("expected a name"); }
            return t.Text;
        }
        void Expect(char c)
        {
            var t = Next();
            if (t.Kind != TK.Symbol || t.Text[0] != c) { i--; throw Fail($"expected \"{c}\""); }
        }
        bool Accept(char c)
        {
            if (Peek is { Kind: TK.Symbol } p && p.Text[0] == c) { i++; return true; }
            return false;
        }
        bool AcceptIdent(string w)
        {
            if (Peek is { Kind: TK.Ident } p && p.Text == w) { i++; return true; }
            return false;
        }
        int Int()
        {
            var t = Next();
            if (t.Kind != TK.Number) { i--; throw Fail("expected a number"); }
            var n = t.Text;
            var neg = n.StartsWith('-');
            var body = neg ? n[1..] : n;
            if (body.StartsWith("0x", StringComparison.OrdinalIgnoreCase))
            {
                if (!int.TryParse(body[2..], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var hv)) throw Fail($"bad number {n}");
                return neg ? -hv : hv;
            }
            if (!int.TryParse(n, NumberStyles.Integer, CultureInfo.InvariantCulture, out var v)) throw Fail($"bad number {n}");
            return v;
        }
        /// Skips one statement up to its `;`, or a `{ … }` block.
        void SkipStatement()
        {
            var depth = 0;
            while (true)
            {
                var t = Next();
                if (t.Kind == TK.Symbol && t.Text == "{") depth++;
                if (t.Kind == TK.Symbol && t.Text == "}") { depth--; if (depth == 0) return; }
                if (t.Kind == TK.Symbol && t.Text == ";" && depth == 0) return;
            }
        }
        /// `[a = 1, (custom).x = { … }]` → the plain ones we care about.
        Dictionary<string, string> FieldOptions()
        {
            var o = new Dictionary<string, string>();
            if (!Accept('[')) return o;
            while (true)
            {
                var key = "";
                if (Accept('(')) { key = "(" + Ident() + ")"; Expect(')'); }
                if (Peek is { Kind: TK.Ident } p) { key += p.Text; i++; }
                Expect('=');
                var value = "";
                var t = Next();
                if (t.Kind is TK.Ident or TK.Number or TK.String) value = t.Text;
                else if (t.Text == "{")
                {
                    i--;
                    var depth = 0;
                    do
                    {
                        var x = Next();
                        if (x.Kind == TK.Symbol && x.Text == "{") depth++;
                        if (x.Kind == TK.Symbol && x.Text == "}") depth--;
                    } while (depth > 0);
                }
                else throw Fail($"unexpected \"{t.Text}\" in options");
                o[key] = value;
                if (Accept(',')) continue;
                Expect(']');
                return o;
            }
        }

        // MARK: Grammar

        public ParsedFile ParseFile()
        {
            var f = new ParsedFile(name);
            while (Peek is { } t)
            {
                if (t.Kind != TK.Ident)
                {
                    if (Accept(';')) continue;
                    throw Fail("unexpected symbol");
                }
                switch (t.Text)
                {
                    case "syntax":
                        i++; Expect('=');
                        var st = Next();
                        if (st.Kind != TK.String) throw Fail("expected syntax string");
                        f.Proto3 = st.Text == "proto3";
                        Expect(';');
                        break;
                    case "edition": i++; SkipStatement(); f.Proto3 = true; break;
                    case "package": i++; f.Package = Ident(); Expect(';'); break;
                    case "import":
                        i++;
                        _ = AcceptIdent("public") || AcceptIdent("weak");
                        var it = Next();
                        if (it.Kind != TK.String) throw Fail("expected import path");
                        f.Imports.Add(it.Text); Expect(';');
                        break;
                    case "option": case "extend": i++; SkipStatement(); break;
                    case "message": i++; f.Messages.Add(Message(f.Proto3)); break;
                    case "enum": i++; f.Enums.Add(Enumeration()); break;
                    case "service": i++; f.Services.Add(Service()); break;
                    default: throw Fail($"unexpected \"{t.Text}\"");
                }
            }
            return f;
        }

        PMessage Message(bool proto3)
        {
            var m = new PMessage(Ident());
            Expect('{');
            Body(m, proto3, null);
            return m;
        }

        void Body(PMessage m, bool proto3, int? oneof)
        {
            while (!Accept('}'))
            {
                if (Accept(';')) continue;
                var w = Ident();
                if (w == "message" && oneof == null) { m.Nested.Add(Message(proto3)); continue; }
                if (w == "enum" && oneof == null) { m.Enums.Add(Enumeration()); continue; }
                if (w is "option" or "reserved" or "extensions" or "extend") { SkipStatement(); continue; }
                if (w == "oneof" && oneof == null)
                {
                    m.Oneofs.Add(Ident());
                    Expect('{');
                    Body(m, proto3, m.Oneofs.Count - 1);
                    continue;
                }
                if (w == "map")
                {
                    Expect('<');
                    var k = Ident(); Expect(',');
                    var v = Ident(); Expect('>');
                    var n = Ident(); Expect('=');
                    var num = Int();
                    var opts = FieldOptions();
                    Expect(';');
                    var entry = new PMessage(Camel(n) + "Entry") { IsMapEntry = true };
                    entry.Fields.Add(new PField { Name = "key", Number = 1, Label = ProtoLabel.optional, Type = k });
                    entry.Fields.Add(new PField { Name = "value", Number = 2, Label = ProtoLabel.optional, Type = v });
                    m.Nested.Add(entry);
                    m.Fields.Add(new PField { Name = n, Number = num, Label = ProtoLabel.repeated, Type = entry.Name, JsonName = opts.GetValueOrDefault("json_name") });
                    continue;
                }
                if (w == "group") throw Fail("groups are not supported");
                var label = ProtoLabel.optional; var type = w; var p3opt = false;
                if (w == "repeated") { label = ProtoLabel.repeated; type = Ident(); }
                else if (w == "required") { label = ProtoLabel.required; type = Ident(); }
                else if (w == "optional") { type = Ident(); p3opt = proto3; }
                var fname = Ident();
                Expect('=');
                var fnum = Int();
                var fo = FieldOptions();
                Expect(';');
                var f = new PField { Name = fname, Number = fnum, Label = label, Type = type, Oneof = oneof, JsonName = fo.GetValueOrDefault("json_name"), Proto3Optional = p3opt };
                if (fo.TryGetValue("packed", out var pk)) f.Packed = pk == "true";
                if (p3opt) { m.Oneofs.Add("_" + fname); f.Oneof = m.Oneofs.Count - 1; }
                m.Fields.Add(f);
            }
        }

        static string Camel(string s)
        {
            var j = ProtoField.ToJsonName(s);
            return j.Length == 0 ? j : char.ToUpperInvariant(j[0]) + j[1..];
        }

        PEnum Enumeration()
        {
            var e = new PEnum(Ident());
            Expect('{');
            while (!Accept('}'))
            {
                if (Accept(';')) continue;
                var w = Ident();
                if (w is "option" or "reserved") { SkipStatement(); continue; }
                Expect('=');
                var n = Int();
                FieldOptions();
                Expect(';');
                e.Values.Add((w, n));
            }
            return e;
        }

        PService Service()
        {
            var s = new PService(Ident());
            Expect('{');
            while (!Accept('}'))
            {
                if (Accept(';')) continue;
                var w = Ident();
                if (w != "rpc") { SkipStatement(); continue; }
                var n = Ident();
                Expect('(');
                var cs = AcceptIdent("stream");
                var input = Ident();
                Expect(')');
                if (!AcceptIdent("returns")) throw Fail("expected \"returns\"");
                Expect('(');
                var ss = AcceptIdent("stream");
                var output = Ident();
                Expect(')');
                if (Peek is { Kind: TK.Symbol, Text: "{" }) SkipStatement(); else Expect(';');
                s.Methods.Add((n, input, output, cs, ss));
            }
            return s;
        }
    }

    // MARK: Linking

    static readonly Dictionary<string, ProtoKind> Scalars = new()
    {
        ["double"] = ProtoKind.@double, ["float"] = ProtoKind.@float, ["int64"] = ProtoKind.int64, ["uint64"] = ProtoKind.uint64,
        ["int32"] = ProtoKind.int32, ["fixed64"] = ProtoKind.fixed64, ["fixed32"] = ProtoKind.fixed32, ["bool"] = ProtoKind.@bool,
        ["string"] = ProtoKind.@string, ["bytes"] = ProtoKind.bytes, ["uint32"] = ProtoKind.uint32, ["sfixed32"] = ProtoKind.sfixed32,
        ["sfixed64"] = ProtoKind.sfixed64, ["sint32"] = ProtoKind.sint32, ["sint64"] = ProtoKind.sint64,
    };

    static ProtoSchema Link(List<ParsedFile> files)
    {
        var messageNames = new HashSet<string>();
        var enumNames = new HashSet<string>();
        void Collect(PMessage m, string scope)
        {
            var full = scope.Length == 0 ? m.Name : scope + "." + m.Name;
            messageNames.Add(full);
            foreach (var n in m.Nested) Collect(n, full);
            foreach (var e in m.Enums) enumNames.Add(full + "." + e.Name);
        }
        foreach (var f in files)
        {
            foreach (var m in f.Messages) Collect(m, f.Package);
            foreach (var e in f.Enums) enumNames.Add(f.Package.Length == 0 ? e.Name : f.Package + "." + e.Name);
        }
        // Protobuf scoping: innermost scope first, then outwards.
        string? Resolve(string t, string scope)
        {
            if (t.StartsWith('.')) { var a = t[1..]; return messageNames.Contains(a) || enumNames.Contains(a) ? a : null; }
            var parts = scope.Split('.', StringSplitOptions.RemoveEmptyEntries).ToList();
            while (true)
            {
                var cand = string.Join(".", parts.Append(t));
                if (messageNames.Contains(cand) || enumNames.Contains(cand)) return cand;
                if (parts.Count == 0) return null;
                parts.RemoveAt(parts.Count - 1);
            }
        }

        var s = new ProtoSchema();
        void Add(PMessage m, string scope, bool proto3)
        {
            var full = scope.Length == 0 ? m.Name : scope + "." + m.Name;
            var pm = new ProtoMessage { FullName = full, Oneofs = m.Oneofs, IsMapEntry = m.IsMapEntry };
            foreach (var f in m.Fields)
            {
                ProtoKind kind; string? typeName = null;
                if (Scalars.TryGetValue(f.Type, out var k)) kind = k;
                else
                {
                    typeName = Resolve(f.Type, full) ?? throw new GrpcException($"Unknown type \"{f.Type}\" in {full}.{f.Name}");
                    kind = messageNames.Contains(typeName) ? ProtoKind.message : ProtoKind.@enum;
                }
                var pf = new ProtoField { Name = f.Name, JsonName = f.JsonName ?? ProtoField.ToJsonName(f.Name), Number = f.Number, Label = f.Label, Kind = kind, TypeName = typeName, Oneof = f.Oneof, Proto3Optional = f.Proto3Optional };
                pf.Packed = f.Label == ProtoLabel.repeated && pf.Packable && (f.Packed ?? proto3);
                pm.Fields.Add(pf);
            }
            s.Messages[full] = pm;
            foreach (var n in m.Nested) Add(n, full, proto3);
            foreach (var e in m.Enums) s.Enums[full + "." + e.Name] = new ProtoEnum { FullName = full + "." + e.Name, Values = e.Values };
        }
        foreach (var f in files)
        {
            s.Files.Add(f.Name);
            foreach (var m in f.Messages) Add(m, f.Package, f.Proto3);
            foreach (var e in f.Enums)
            {
                var full = f.Package.Length == 0 ? e.Name : f.Package + "." + e.Name;
                s.Enums[full] = new ProtoEnum { FullName = full, Values = e.Values };
            }
            foreach (var sv in f.Services)
            {
                var full = f.Package.Length == 0 ? sv.Name : f.Package + "." + sv.Name;
                var svc = new ProtoService { FullName = full };
                foreach (var m in sv.Methods)
                {
                    var input = Resolve(m.Input, full);
                    if (input == null || !messageNames.Contains(input)) throw new GrpcException($"Unknown type \"{m.Input}\" in rpc {m.Name}");
                    var output = Resolve(m.Output, full);
                    if (output == null || !messageNames.Contains(output)) throw new GrpcException($"Unknown type \"{m.Output}\" in rpc {m.Name}");
                    svc.Methods.Add(new ProtoMethod(full, m.Name, input, output, m.Cs, m.Ss));
                }
                s.Services.Add(svc);
            }
        }
        return s;
    }

    /// The google/protobuf types most APIs use, so their imports work with no files around.
    public static readonly Dictionary<string, string> WellKnown = new()
    {
        ["google/protobuf/empty.proto"] = "syntax = \"proto3\"; package google.protobuf; message Empty {}",
        ["google/protobuf/timestamp.proto"] = "syntax = \"proto3\"; package google.protobuf; message Timestamp { int64 seconds = 1; int32 nanos = 2; }",
        ["google/protobuf/duration.proto"] = "syntax = \"proto3\"; package google.protobuf; message Duration { int64 seconds = 1; int32 nanos = 2; }",
        ["google/protobuf/field_mask.proto"] = "syntax = \"proto3\"; package google.protobuf; message FieldMask { repeated string paths = 1; }",
        ["google/protobuf/any.proto"] = "syntax = \"proto3\"; package google.protobuf; message Any { string type_url = 1; bytes value = 2; }",
        ["google/protobuf/struct.proto"] = """
            syntax = "proto3"; package google.protobuf;
            message Struct { map<string, Value> fields = 1; }
            message Value { oneof kind { NullValue null_value = 1; double number_value = 2; string string_value = 3; bool bool_value = 4; Struct struct_value = 5; ListValue list_value = 6; } }
            enum NullValue { NULL_VALUE = 0; }
            message ListValue { repeated Value values = 1; }
            """,
        ["google/protobuf/wrappers.proto"] = """
            syntax = "proto3"; package google.protobuf;
            message DoubleValue { double value = 1; } message FloatValue { float value = 1; }
            message Int64Value { int64 value = 1; } message UInt64Value { uint64 value = 1; }
            message Int32Value { int32 value = 1; } message UInt32Value { uint32 value = 1; }
            message BoolValue { bool value = 1; } message StringValue { string value = 1; } message BytesValue { bytes value = 1; }
            """,
    };
}
