using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Postix.Core;

/// A small YAML reader for API files (OpenAPI, Insomnia): block mappings and sequences, plain and quoted scalars,
/// block scalars (| >), flow collections, comments, anchors and aliases (&a, *a, <<: *a). Gives JsonNode values.
public static class Yaml
{
    public sealed class ParseException(int line, string message) : Exception($"YAML, line {line}: {message}");

    sealed record Line(int Number, int Indent, string Text, string Raw);

    public static JsonNode? Parse(string text)
    {
        aliases = 0; copied = 0;
        return new Parser(text).Document();
    }

    /// Aliases copy their value: a file of nested aliases ("billion laughs") is refused instead of exploding.
    [ThreadStatic] static int aliases, copied;
    const int MaxAliases = 10_000, MaxCopiedNodes = 1_000_000;

    static int Size(JsonNode? n) => n switch
    {
        JsonObject o => 1 + o.Sum(kv => Size(kv.Value)),
        JsonArray a => 1 + a.Sum(Size),
        _ => 1,
    };

    /// An anchor's own value is copied freely; `alias` marks a use of *name, which is counted.
    static JsonNode? Copy(JsonNode? n, bool alias = false)
    {
        if (alias)
        {
            if (++aliases > MaxAliases) throw new ParseException(0, $"too many aliases (*name): more than {MaxAliases:N0}");
            copied += Size(n);
            if (copied > MaxCopiedNodes) throw new ParseException(0, "aliases expand to more than a million values");
        }
        return n?.DeepClone();
    }

    sealed class Parser
    {
        readonly List<Line> lines = new();
        int i;
        readonly Dictionary<string, JsonNode?> anchors = new();

        public Parser(string text)
        {
            var raw = text.Replace("\r\n", "\n").Replace("\t", "  ").Split('\n');
            for (int n = 0; n < raw.Length; n++)
            {
                var r = raw[n];
                var indent = r.TakeWhile(c => c == ' ').Count();
                lines.Add(new(n + 1, indent, StripComment(r[indent..]), r));
            }
        }

        static string StripComment(string s)
        {
            char quote = '\0'; char prev = ' ';
            for (int k = 0; k < s.Length; k++)
            {
                var ch = s[k];
                if (quote != '\0') { if (ch == quote) quote = '\0'; }
                else if (ch is '"' or '\'') { if (prev is ' ' or ':' or '[' or '{' or ',' or '-' || k == 0) quote = ch; }
                else if (ch == '#' && (k == 0 || prev == ' ')) return s[..k].Trim(' ');
                prev = ch;
            }
            return s.Trim(' ');
        }

        ParseException Fail(string m) => new(i < lines.Count ? lines[i].Number : lines.Count, m);

        void SkipBlank()
        {
            while (i < lines.Count && (lines[i].Text.Length == 0 || lines[i].Text == "---" || lines[i].Text.StartsWith('%'))) i++;
        }

        public JsonNode? Document()
        {
            SkipBlank();
            if (i >= lines.Count) return null;
            var v = Node(0);
            SkipBlank();
            if (i < lines.Count && lines[i].Text != "...") throw Fail("unexpected text: " + lines[i].Text[..Math.Min(40, lines[i].Text.Length)]);
            return v;
        }

        static bool IsSeqItem(string t) => t == "-" || t.StartsWith("- ");

        /// Where the key's colon is, if this line is "key: …" (quotes and brackets respected); -1 if not.
        static int KeyColon(string t)
        {
            if (t.StartsWith('[') || t.StartsWith('{')) return -1;
            char quote = '\0'; int depth = 0;
            for (int k = 0; k < t.Length; k++)
            {
                var ch = t[k];
                if (quote != '\0') { if (ch == quote) quote = '\0'; }
                else if (ch is '"' or '\'' && k == 0) quote = ch;
                else if (ch is '[' or '{') depth++;
                else if (ch is ']' or '}') depth--;
                else if (ch == ':' && depth <= 0 && (k + 1 == t.Length || t[k + 1] == ' ')) return k;
            }
            return -1;
        }

        JsonNode? Node(int minIndent)
        {
            SkipBlank();
            if (i >= lines.Count || lines[i].Indent < minIndent) return null;
            var l = lines[i];
            if (IsSeqItem(l.Text)) return Sequence(l.Indent);
            if (KeyColon(l.Text) >= 0) return Mapping(l.Indent);
            i++;
            return Value(l.Text, l.Indent - 1);
        }

        JsonArray Sequence(int indent)
        {
            var o = new JsonArray();
            while (true)
            {
                SkipBlank();
                if (i >= lines.Count || lines[i].Indent != indent || !IsSeqItem(lines[i].Text)) break;
                var l = lines[i];
                var content = l.Text == "-" ? "" : l.Text[2..].Trim(' ');
                if (content.Length == 0) { i++; o.Add(Node(indent + 1)); }
                else if (IsSeqItem(content) || KeyColon(content) >= 0)
                {
                    var col = l.Indent + (l.Text.Length - content.Length);
                    lines[i] = l with { Indent = col, Text = content };
                    o.Add(Node(col));
                }
                else { i++; o.Add(Value(content, indent)); }
            }
            return o;
        }

        JsonObject Mapping(int indent)
        {
            var o = new JsonObject();
            while (true)
            {
                SkipBlank();
                if (i >= lines.Count || lines[i].Indent != indent || IsSeqItem(lines[i].Text)) break;
                var colon = KeyColon(lines[i].Text);
                if (colon < 0) break;
                var l = lines[i];
                var key = UnquoteKey(l.Text[..colon].Trim(' '));
                var rest = l.Text[(colon + 1)..].Trim(' ');
                i++;
                string? anchor = null;
                if (rest.StartsWith('&'))
                {
                    var name = new string(rest.Skip(1).TakeWhile(c => !char.IsWhiteSpace(c)).ToArray());
                    anchor = name; rest = rest[(name.Length + 1)..].Trim(' ');
                }
                if (rest.StartsWith('!')) rest = new string(rest.SkipWhile(c => !char.IsWhiteSpace(c)).ToArray()).Trim(' ');
                JsonNode? v;
                if (rest.Length == 0)
                {
                    SkipBlank();
                    if (i < lines.Count && lines[i].Indent > indent) v = Node(indent + 1);
                    else if (i < lines.Count && lines[i].Indent == indent && IsSeqItem(lines[i].Text)) v = Sequence(indent);
                    else v = null;
                }
                else v = Value(rest, indent);
                if (anchor != null) anchors[anchor] = Copy(v);
                if (key == "<<")
                {
                    var maps = v is JsonArray a ? a.ToList() : [v];
                    foreach (var m in maps)
                        if (m is JsonObject mo)
                            foreach (var kv in mo) if (!o.ContainsKey(kv.Key)) o[kv.Key] = Copy(kv.Value);
                }
                else o[key] = v;
            }
            return o;
        }

        static string UnquoteKey(string k)
        {
            if (k.Length >= 2 && k[0] == '"' && k[^1] == '"') return UnescapeDouble(k[1..^1]);
            if (k.Length >= 2 && k[0] == '\'' && k[^1] == '\'') return k[1..^1].Replace("''", "'");
            return k;
        }

        JsonNode? Value(string text, int indent)
        {
            var t = text;
            if (t.StartsWith('*')) return Copy(anchors.GetValueOrDefault(t[1..]), alias: true);
            string? anchor = null;
            if (t.StartsWith('&'))
            {
                var name = new string(t.Skip(1).TakeWhile(c => !char.IsWhiteSpace(c)).ToArray());
                anchor = name; t = t[(name.Length + 1)..].Trim(' ');
                if (t.Length == 0) { var n = Node(indent + 1); anchors[anchor] = Copy(n); return n; }
            }
            JsonNode? v;
            if (t.StartsWith('|') || t.StartsWith('>')) v = JsonValue.Create(BlockScalar(t, indent));
            else if (t.StartsWith('[') || t.StartsWith('{'))
            {
                var all = t;
                while (!Balanced(all) && i < lines.Count) { all += " " + lines[i].Text; i++; }
                v = new Flow(all, anchors).Parse();
            }
            else if (t.StartsWith('"'))
            {
                var all = t;
                while (!ClosedDouble(all) && i < lines.Count) { all += lines[i].Text.Length == 0 ? "\n" : " " + lines[i].Text; i++; }
                v = JsonValue.Create(UnescapeDouble(all.Length >= 2 ? all[1..^1] : ""));
            }
            else if (t.StartsWith('\''))
            {
                var all = t;
                while (!ClosedSingle(all) && i < lines.Count) { all += " " + lines[i].Text; i++; }
                v = JsonValue.Create((all.Length >= 2 ? all[1..^1] : "").Replace("''", "'"));
            }
            else
            {
                var all = t;
                while (i < lines.Count && lines[i].Indent > indent && lines[i].Text.Length > 0 && KeyColon(lines[i].Text) < 0 && !IsSeqItem(lines[i].Text))
                { all += " " + lines[i].Text; i++; }
                v = Scalar(all);
            }
            if (anchor != null) anchors[anchor] = Copy(v);
            return v;
        }

        string BlockScalar(string header, int indent)
        {
            var folded = header.StartsWith('>');
            char chomp = header.Contains('-') ? '-' : header.Contains('+') ? '+' : '\0';
            var body = new List<string>();
            int? blockIndent = null;
            while (i < lines.Count)
            {
                var raw = lines[i].Raw;
                var ind = raw.TakeWhile(c => c == ' ').Count();
                var blank = raw.Trim().Length == 0;
                if (!blank && ind <= indent) break;
                if (!blank && blockIndent == null) blockIndent = ind;
                body.Add(blank ? "" : raw[Math.Min(ind, blockIndent ?? ind)..]);
                i++;
            }
            while (chomp != '+' && body.Count > 0 && body[^1] == "") body.RemoveAt(body.Count - 1);
            string s;
            if (folded)
            {
                var sb = new StringBuilder();
                for (int k = 0; k < body.Count; k++)
                {
                    if (k > 0) sb.Append(body[k].Length == 0 || body[k - 1].Length == 0 || body[k].StartsWith(' ') ? "\n" : " ");
                    sb.Append(body[k]);
                }
                s = sb.ToString();
            }
            else s = string.Join("\n", body);
            return chomp == '-' ? s : s + "\n";
        }

        static bool Balanced(string s)
        {
            int depth = 0; char quote = '\0';
            foreach (var ch in s)
            {
                if (quote != '\0') { if (ch == quote) quote = '\0'; }
                else if (ch is '"' or '\'') quote = ch;
                else if (ch is '[' or '{') depth++;
                else if (ch is ']' or '}') depth--;
            }
            return depth <= 0;
        }
        static bool ClosedDouble(string s)
        {
            if (s.Length < 2 || s[^1] != '"') return false;
            int bs = 0;
            for (int k = s.Length - 2; k >= 0 && s[k] == '\\'; k--) bs++;
            return bs % 2 == 0;
        }
        static bool ClosedSingle(string s) => s.Length >= 2 && s[^1] == '\'' && !s[1..^1].Replace("''", "").Contains('\'');

        public static string UnescapeDouble(string s)
        {
            var o = new StringBuilder();
            for (int k = 0; k < s.Length; k++)
            {
                var ch = s[k];
                if (ch != '\\' || k + 1 >= s.Length) { o.Append(ch); continue; }
                var n = s[++k];
                switch (n)
                {
                    case 'n': o.Append('\n'); break;
                    case 't': o.Append('\t'); break;
                    case 'r': o.Append('\r'); break;
                    case '0': o.Append('\0'); break;
                    case '"': o.Append('"'); break;
                    case '\\': o.Append('\\'); break;
                    case '/': o.Append('/'); break;
                    case ' ': o.Append(' '); break;
                    case 'u': case 'x':
                        var len = n == 'u' ? 4 : 2;
                        var hex = s.Substring(k + 1, Math.Min(len, s.Length - k - 1));
                        k += hex.Length;
                        if (int.TryParse(hex, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var code)) o.Append(char.ConvertFromUtf32(code));
                        break;
                    default: o.Append('\\').Append(n); break;
                }
            }
            return o.ToString();
        }

        public static JsonNode? Scalar(string s)
        {
            switch (s)
            {
                case "" or "~" or "null" or "Null" or "NULL": return null;
                case "true" or "True" or "TRUE": return JsonValue.Create(true);
                case "false" or "False" or "FALSE": return JsonValue.Create(false);
            }
            if (Regex.IsMatch(s, "^[-+]?[0-9]+$") && long.TryParse(s.Replace("+", ""), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var n)) return JsonValue.Create(n);
            if (Regex.IsMatch(s, "^[-+]?([0-9]+\\.[0-9]*|\\.[0-9]+)([eE][-+]?[0-9]+)?$") && double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var d)) return JsonValue.Create(d);
            return JsonValue.Create(s);
        }
    }

    /// [a, "b", {c: 1}] and {a: 1, b: [x, y]}.
    sealed class Flow(string c, Dictionary<string, JsonNode?> anchors)
    {
        int i;
        void Ws() { while (i < c.Length && c[i] is ' ' or '\n') i++; }
        public JsonNode? Parse() { Ws(); return Item(); }
        JsonNode? Item()
        {
            Ws();
            if (i >= c.Length) return null;
            if (c[i] == '[')
            {
                i++; var a = new JsonArray();
                while (true)
                {
                    Ws(); if (i < c.Length && c[i] == ']') { i++; break; }
                    a.Add(Item()); Ws();
                    if (i < c.Length && c[i] == ',') { i++; continue; }
                    if (i < c.Length && c[i] == ']') { i++; break; }
                    throw new ParseException(0, "a flow list is not closed");
                }
                return a;
            }
            if (c[i] == '{')
            {
                i++; var o = new JsonObject();
                while (true)
                {
                    Ws(); if (i < c.Length && c[i] == '}') { i++; break; }
                    var k = Item(); Ws();
                    JsonNode? v = null;
                    if (i < c.Length && c[i] == ':') { i++; v = Item(); Ws(); }
                    o[k is JsonValue kv ? kv.ToString() : k?.ToJsonString() ?? "null"] = v;
                    if (i < c.Length && c[i] == ',') { i++; continue; }
                    if (i < c.Length && c[i] == '}') { i++; break; }
                    throw new ParseException(0, "a flow map is not closed");
                }
                return o;
            }
            if (c[i] is '"' or '\'')
            {
                var q = c[i]; i++; var s = new StringBuilder();
                while (i < c.Length)
                {
                    if (q == '\'' && c[i] == '\'' && i + 1 < c.Length && c[i + 1] == '\'') { s.Append('\''); i += 2; continue; }
                    if (q == '"' && c[i] == '\\' && i + 1 < c.Length) { s.Append(c[i]).Append(c[i + 1]); i += 2; continue; }
                    if (c[i] == q) { i++; break; }
                    s.Append(c[i]); i++;
                }
                return JsonValue.Create(q == '"' ? Parser.UnescapeDouble(s.ToString()) : s.ToString());
            }
            var sb = new StringBuilder();
            while (i < c.Length && !",]}".Contains(c[i]) && !(c[i] == ':' && (i + 1 >= c.Length || c[i + 1] == ' '))) { sb.Append(c[i]); i++; }
            var t = sb.ToString().Trim(' ');
            if (t.StartsWith('*')) return Copy(anchors.GetValueOrDefault(t[1..]), alias: true);
            return Parser.Scalar(t);
        }
    }
}
