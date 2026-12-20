using System.Text;
using System.Text.RegularExpressions;

namespace Postix.Core;

public enum VarScope { environment, collection, globals }

/// Postman's variable scopes shared by every request and script of a run.
/// Lookup order for {{name}}: local → environment → collection → globals.
public sealed class VariableStore
{
    readonly object gate = new();
    readonly Dictionary<VarScope, Dictionary<string, string>> scopes = new()
    {
        [VarScope.environment] = new(), [VarScope.collection] = new(), [VarScope.globals] = new(),
    };

    public VariableStore() { }
    public VariableStore(Dictionary<string, string> env, Dictionary<string, string> collection, Dictionary<string, string> globals)
    {
        scopes[VarScope.environment] = new(env); scopes[VarScope.collection] = new(collection); scopes[VarScope.globals] = new(globals);
    }

    public string? Get(VarScope s, string key) { lock (gate) return scopes[s].TryGetValue(key, out var v) ? v : null; }
    public void Set(VarScope s, string key, string value) { lock (gate) scopes[s][key] = value; }
    public void Unset(VarScope s, string key) { lock (gate) scopes[s].Remove(key); }
    public void Clear(VarScope s) { lock (gate) scopes[s].Clear(); }
    public Dictionary<string, string> All(VarScope s) { lock (gate) return new(scopes[s]); }

    public string? Lookup(string key, IReadOnlyDictionary<string, string>? locals = null)
    {
        if (locals != null && locals.TryGetValue(key, out var l)) return l;
        lock (gate)
            foreach (var s in new[] { VarScope.environment, VarScope.collection, VarScope.globals })
                if (scopes[s].TryGetValue(key, out var v)) return v;
        return null;
    }

    /// Fills {{name}} and {{$dynamic}}; unknown names stay as they are.
    public string ReplaceIn(string text, IReadOnlyDictionary<string, string>? locals = null)
    {
        if (!text.Contains("{{")) return text;
        return Vars.Pattern.Replace(text, m =>
        {
            var name = m.Groups[1].Value.Trim();
            if (name.StartsWith('$')) return Vars.Dynamic(name[1..]) ?? m.Value;
            return Lookup(name, locals) ?? m.Value;
        });
    }
}

public static class Vars
{
    public static readonly Regex Pattern = new(@"\{\{\s*([^{}]+?)\s*\}\}", RegexOptions.Compiled);
    /// {{name}} with the exact braces, for finding the token under the mouse.
    public static readonly Regex Token = new(@"\{\{([^{}]+)\}\}", RegexOptions.Compiled);

    public static IEnumerable<string> Names(string text) =>
        Pattern.Matches(text).Select(m => m.Groups[1].Value.Trim()).Where(n => n.Length > 0).Distinct();

    /// Postman's dynamic variables ({{$guid}}, {{$timestamp}}, …); a new value every time.
    public static string? Dynamic(string name)
    {
        var r = Random.Shared;
        string Letters(int n, string set = "abcdefghijklmnopqrstuvwxyz") => new(Enumerable.Range(0, n).Select(_ => set[r.Next(set.Length)]).ToArray());
        return name switch
        {
            "guid" or "randomUUID" => Guid.NewGuid().ToString(),
            "timestamp" => DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(),
            "isoTimestamp" => DateTime.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'"),
            "randomInt" => r.Next(0, 1001).ToString(),
            "randomBoolean" => r.Next(2) == 0 ? "true" : "false",
            "randomAlphaNumeric" => Letters(1, "abcdefghijklmnopqrstuvwxyz0123456789"),
            "randomEmail" => Letters(8) + "@example.com",
            "randomFirstName" => new[] { "Alex", "Sam", "Maria", "John", "Lena", "Omar" }[r.Next(6)],
            "randomLastName" => new[] { "Smith", "Brown", "Ivanova", "Lee", "Garcia", "Khan" }[r.Next(6)],
            "randomPhoneNumber" => $"{r.Next(200, 1000):000}-{r.Next(0, 1000):000}-{r.Next(0, 10000):0000}",
            "randomColor" => new[] { "red", "green", "blue", "orange", "purple" }[r.Next(5)],
            _ => null,
        };
    }
}

/// What the hover card / tooltip over a {{variable}} shows.
public sealed record VariableInfo(string Name, string? Value, string Scope, bool Secret = false, bool IsDynamic = false);

public static class VariableHint
{
    public sealed record Layer(string Scope, IEnumerable<EnvVariable> Values);

    static readonly System.Text.RegularExpressions.Regex[] NamePatterns =
    {
        new(@"""([A-Za-z_$][\w$.-]*)""\s*:\s*""?$"),                                       // JSON
        new(@"(?:^|[?&;\s])([A-Za-z_][\w.-]*)=$"),                                          // query / form
        new(@"^\s*([A-Za-z][\w-]*)\s*:\s*$", System.Text.RegularExpressions.RegexOptions.Multiline),   // header line
    };

    /// "Set as Variable": a name for the selected value from what stands just before it (the same rules as on the Mac).
    public static string SuggestName(string before)
    {
        var tail = before.Length > 200 ? before[^200..] : before;
        foreach (var re in NamePatterns)
            if (re.Match(tail) is { Success: true } m) return m.Groups[1].Value;
        return "";
    }

    /// A name a variable may have: not empty, no braces, no $ (dynamic variables), no spaces at the ends.
    public static string? ValidName(string? name)
    {
        var n = (name ?? "").Trim();
        return n.Length == 0 || n.Contains('{') || n.Contains('}') || n.StartsWith('$') || n.Contains('\n') ? null : n;
    }

    public static VariableInfo Info(string name, IEnumerable<Layer> layers)
    {
        if (name.StartsWith('$'))
        {
            var sample = Vars.Dynamic(name[1..]);
            return new(name, sample, sample == null ? "" : "Dynamic", IsDynamic: true);
        }
        foreach (var layer in layers)
        {
            var v = layer.Values.LastOrDefault(x => x.Enabled && !x.IsScript && x.Key == name);
            if (v != null) return new(name, v.Value, layer.Scope, v.Type == EnvValueType.secret);
        }
        return new(name, null, "");
    }

    public static string Describe(VariableInfo i)
    {
        if (i.IsDynamic) return i.Value == null ? $"{{{{{i.Name}}}}} — unknown dynamic variable" : $"{{{{{i.Name}}}}} — new on every Send, e.g. {i.Value}";
        if (i.Value == null) return $"{{{{{i.Name}}}}} — not defined in the environment, collection or globals";
        var shown = i.Secret ? new string('•', Math.Clamp(i.Value.Length, 6, 16)) + "  secret"
            : i.Value.Length == 0 ? "(empty)" : i.Value.Length > 200 ? i.Value[..200] + $"… ({i.Value.Length} characters)" : i.Value;
        return $"{{{{{i.Name}}}}} = {shown}    · {i.Scope}";
    }
}

/// Re-indents JSON without reordering keys (Postman's Beautify); {{variables}} stay intact; broken JSON comes back as is.
public static class JsonFormat
{
    public static string Pretty(string s)
    {
        var t = s.Trim();
        if (!(t.StartsWith('{') || t.StartsWith('['))) return s;
        var b = Encoding.UTF8.GetBytes(t);
        int n = b.Length, depth = 0, i = 0;
        var o = new List<byte>(n + n / 2);
        static bool Space(byte c) => c is 0x20 or 0x0A or 0x0D or 0x09;
        void Newline() { o.Add(0x0A); for (int k = 0; k < depth; k++) { o.Add(0x20); o.Add(0x20); } }
        while (i < n)
        {
            var c = b[i];
            if (c == (byte)'"')
            {
                int j = i + 1;
                while (j < n && b[j] != (byte)'"') j += b[j] == (byte)'\\' ? 2 : 1;
                for (int k = i; k <= Math.Min(j, n - 1); k++) o.Add(b[k]);
                i = j + 1; continue;
            }
            if (c == (byte)'{' && i + 1 < n && b[i + 1] == (byte)'{')
            {
                int j = i;
                while (j + 1 < n && !(b[j] == (byte)'}' && b[j + 1] == (byte)'}')) j++;
                for (int k = i; k <= Math.Min(j + 1, n - 1); k++) o.Add(b[k]);
                i = j + 2; continue;
            }
            switch (c)
            {
                case (byte)'{' or (byte)'[':
                    {
                        int j = i + 1;
                        while (j < n && Space(b[j])) j++;
                        if (j < n && b[j] == (c == (byte)'{' ? (byte)'}' : (byte)']')) { o.Add(c); o.Add(b[j]); i = j + 1; continue; }
                        o.Add(c); depth++; Newline();
                        break;
                    }
                case (byte)'}' or (byte)']': depth--; Newline(); o.Add(c); break;
                case (byte)',': o.Add(c); Newline(); break;
                case (byte)':': o.Add(c); o.Add(0x20); break;
                default: if (!Space(c)) o.Add(c); break;
            }
            i++;
        }
        return depth == 0 ? Encoding.UTF8.GetString(o.ToArray()) : s;
    }

    public static bool IsValid(string s)
    {
        try { using var _ = System.Text.Json.JsonDocument.Parse(s); return true; } catch { return false; }
    }
}

/// Logs never get query values, URL passwords or header values.
public static class Redact
{
    public static string Url(string url)
    {
        var s = Regex.Replace(url, @"://([^/@:]+):[^/@]*@", "://$1:***@");
        var q = s.IndexOf('?');
        if (q < 0) return s;
        var hash = s.IndexOf('#', q);
        var query = hash < 0 ? s[(q + 1)..] : s[(q + 1)..hash];
        var red = string.Join("&", query.Split('&').Select(p => { var e = p.IndexOf('='); return e < 0 ? p : p[..e] + "=***"; }));
        return s[..(q + 1)] + red + (hash < 0 ? "" : s[hash..]);
    }
}
