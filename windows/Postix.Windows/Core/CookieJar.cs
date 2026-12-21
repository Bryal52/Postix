using System.Globalization;
using System.Text;
using System.Text.Json;

namespace Postix.Core;

/// A cookie as Postix keeps it (Postman's cookie jar).
public sealed class StoredCookie
{
    public string Name { get; set; } = "";
    public string Value { get; set; } = "";
    /// Without a leading dot.
    public string Domain { get; set; } = "";
    public string Path { get; set; } = "/";
    public DateTimeOffset? Expires { get; set; }
    public bool Secure { get; set; }
    public bool HttpOnly { get; set; }
    /// Set without a Domain attribute: only for exactly this host.
    public bool HostOnly { get; set; } = true;

    public bool IsExpired(DateTimeOffset now) => Expires is { } e && e <= now;

    public bool Matches(Uri url, DateTimeOffset now)
    {
        if (IsExpired(now)) return false;
        var host = url.Host.ToLowerInvariant();
        var domainOk = HostOnly ? host == Domain : host == Domain || host.EndsWith("." + Domain, StringComparison.Ordinal);
        if (!domainOk) return false;
        if (Secure && url.Scheme != Uri.UriSchemeHttps) return false;
        var p = url.AbsolutePath.Length == 0 ? "/" : url.AbsolutePath;
        return p == Path || p.StartsWith(Path.EndsWith('/') ? Path : Path + "/", StringComparison.Ordinal);
    }
}

/// Cookies from responses, sent back on later requests to the same site, readable and writable from scripts
/// (pm.cookies, pm.cookies.jar()). Kept between launches (cookies.json), sealed like the other data files when
/// "Encrypt data files" is on. Values never go to the log.
public sealed class CookieJar
{
    /// The app sets one with a file (App.axaml.cs); tests and checks get this in-memory one.
    public static CookieJar Shared { get; set; } = new();

    readonly object gate = new();
    List<StoredCookie> cookies = new();
    readonly string? file;
    readonly ISecretBox? box;
    readonly Func<bool> seal;
    bool loaded;
    public int Version { get; private set; }

    /// file: null keeps the jar in memory only. seal: write the file encrypted with `box`.
    public CookieJar(string? file = null, ISecretBox? box = null, Func<bool>? seal = null)
    {
        this.file = file; this.box = box; this.seal = seal ?? (() => false);
        if (file == null) loaded = true;
    }

    void LoadIfNeeded()
    {
        if (loaded) return;
        loaded = true;
        if (file == null || !File.Exists(file)) return;
        try
        {
            var data = File.ReadAllBytes(file);
            if (Sealed.IsSealed(data))
            {
                if (box == null || Sealed.Open(box, data, out _) is not { } plain)
                {
                    var aside = System.IO.Path.Combine(System.IO.Path.GetDirectoryName(file)!, $"cookies-unreadable-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}.bin");
                    try { File.Move(file, aside); } catch { }
                    Log.Error("cookies", "Could not decrypt the cookie jar: moved aside as " + System.IO.Path.GetFileName(aside));
                    return;
                }
                data = plain;
            }
            cookies = (JsonSerializer.Deserialize<List<StoredCookie>>(data) ?? new()).Where(c => !c.IsExpired(DateTimeOffset.UtcNow)).ToList();
        }
        catch { Log.Error("cookies", "Could not read the cookie jar"); }
    }

    void Save()
    {
        if (file == null) return;
        try
        {
            var json = JsonSerializer.SerializeToUtf8Bytes(cookies);
            AtomicFile.Write(file, seal() && box != null ? Sealed.Seal(box, json) : json);
        }
        catch (Exception e) { Log.Error("cookies", "Could not save the cookie jar: " + e.GetType().Name); }
    }

    void Change(Action<List<StoredCookie>> body)
    {
        lock (gate) { LoadIfNeeded(); body(cookies); Version++; Save(); }
    }

    /// Keeps the cookies a response set (Set-Cookie headers).
    public void Store(IEnumerable<Header> headers, Uri url, DateTimeOffset? now = null)
    {
        var t = now ?? DateTimeOffset.UtcNow;
        var parsed = headers.Where(h => h.Name.Equals("Set-Cookie", StringComparison.OrdinalIgnoreCase))
            .Select(h => Parse(h.Value, url, t)).OfType<StoredCookie>().ToList();
        if (parsed.Count == 0) return;
        Change(list =>
        {
            foreach (var c in parsed)
            {
                list.RemoveAll(x => x.Name == c.Name && x.Domain == c.Domain && x.Path == c.Path);
                if (!c.IsExpired(t)) list.Add(c);   // an expiry in the past deletes it
            }
        });
    }

    /// A domain cookies must not be set for: one label ("com"), or a common public second level ("co.uk", "com.uz").
    public static bool PublicSuffixLike(string domain)
    {
        var labels = domain.ToLowerInvariant().Split('.', StringSplitOptions.RemoveEmptyEntries);
        if (labels.Length <= 1) return true;
        string[] second = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go", "mil", "int", "biz", "info", "nom", "ltd", "plc", "me", "sch"];
        return labels.Length == 2 && second.Contains(labels[0]);
    }

    /// One Set-Cookie value (RFC 6265): name=value; Domain; Path; Expires; Max-Age; Secure; HttpOnly. Null when refused.
    public static StoredCookie? Parse(string header, Uri url, DateTimeOffset now)
    {
        var parts = header.Split(';');
        var first = parts[0];
        var eq = first.IndexOf('=');
        if (eq <= 0) return null;
        var c = new StoredCookie { Name = first[..eq].Trim(), Value = first[(eq + 1)..].Trim().Trim('"'), Domain = url.Host.ToLowerInvariant() };
        if (c.Name.Length == 0) return null;
        // Default path: the request path up to its last slash
        var rp = url.AbsolutePath;
        c.Path = rp.Length == 0 || rp[0] != '/' || rp.LastIndexOf('/') == 0 ? "/" : rp[..rp.LastIndexOf('/')];
        DateTimeOffset? maxAge = null;
        foreach (var raw in parts.Skip(1))
        {
            var i = raw.IndexOf('=');
            var key = (i < 0 ? raw : raw[..i]).Trim().ToLowerInvariant();
            var val = i < 0 ? "" : raw[(i + 1)..].Trim();
            switch (key)
            {
                case "domain":
                    var d = val.TrimStart('.').ToLowerInvariant();
                    if (d.Length == 0) break;
                    var host = url.Host.ToLowerInvariant();
                    if (host != d && !host.EndsWith("." + d, StringComparison.Ordinal)) return null;   // not this site's
                    // No "supercookies": a top-level or public second-level domain (com, uz, co.uk…) would follow
                    // the user to every API under it.
                    if (PublicSuffixLike(d)) return null;
                    c.Domain = d; c.HostOnly = false;
                    break;
                case "path": if (val.StartsWith('/')) c.Path = val; break;
                case "expires":
                    if (DateTimeOffset.TryParse(val.Replace("-", " "), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var e)) c.Expires = e;
                    break;
                case "max-age":
                    if (long.TryParse(val, out var s)) maxAge = s <= 0 ? DateTimeOffset.MinValue : now.AddSeconds(s);
                    break;
                case "secure": c.Secure = true; break;
                case "httponly": c.HttpOnly = true; break;
            }
        }
        if (maxAge != null) c.Expires = maxAge;   // Max-Age wins over Expires
        return c;
    }

    /// Cookies to send to `url`, longest path first (RFC 6265 order).
    public List<StoredCookie> CookiesFor(Uri url, DateTimeOffset? now = null)
    {
        lock (gate)
        {
            LoadIfNeeded();
            var t = now ?? DateTimeOffset.UtcNow;
            return cookies.Where(c => c.Matches(url, t)).OrderByDescending(c => c.Path.Length).ToList();
        }
    }

    /// The Cookie header for `url`, or null when there's nothing to send.
    public string? Header(Uri url)
    {
        var list = CookiesFor(url);
        return list.Count == 0 ? null : string.Join("; ", list.Select(c => c.Name + "=" + c.Value));
    }

    // pm.cookies.jar()

    public void Set(Uri url, string name, string value, string path = "/", DateTimeOffset? expires = null, bool secure = false, bool httpOnly = false)
    {
        var host = url.Host.ToLowerInvariant();
        if (host.Length == 0 || name.Length == 0) return;
        Change(list =>
        {
            list.RemoveAll(x => x.Name == name && x.Domain == host && x.Path == path);
            list.Add(new StoredCookie { Name = name, Value = value, Domain = host, Path = path, Expires = expires, Secure = secure, HttpOnly = httpOnly, HostOnly = true });
        });
    }

    public void Unset(Uri url, string name)
    {
        var match = CookiesFor(url).Where(c => c.Name == name).ToList();
        if (match.Count > 0) Change(list => list.RemoveAll(match.Contains));
    }

    /// Removes every cookie that would be sent to `url`.
    public void Clear(Uri url)
    {
        var match = CookiesFor(url);
        if (match.Count > 0) Change(list => list.RemoveAll(match.Contains));
    }

    public List<StoredCookie> All() { lock (gate) { LoadIfNeeded(); return cookies.ToList(); } }
    public void RemoveAll() => Change(list => list.Clear());
}

/// A data file for the Collection Runner: CSV (RFC 4180) or a JSON array of objects. Each row is one iteration.
public sealed class RunData
{
    public List<string> Columns { get; } = new();
    /// Row values keep their JSON types (numbers, booleans, objects) for scripts; CSV values are strings.
    public List<Dictionary<string, JsonElement>> Rows { get; } = new();
    public string Name { get; set; } = "";

    public sealed class DataException(string message) : Exception(message);

    public static RunData Load(string path)
    {
        var text = File.ReadAllText(path, Encoding.UTF8);
        var d = path.EndsWith(".json", StringComparison.OrdinalIgnoreCase) || text.TrimStart().StartsWith('[') ? FromJson(text) : FromCsv(text);
        d.Name = System.IO.Path.GetFileName(path);
        return d;
    }

    public static RunData FromJson(string text)
    {
        JsonDocument doc;
        try { doc = JsonDocument.Parse(text.TrimStart('﻿')); }
        catch (JsonException e) { throw new DataException("The data file is not valid JSON: " + e.Message); }
        using var _ = doc;
        if (doc.RootElement.ValueKind != JsonValueKind.Array) throw new DataException("A JSON data file must be an array of objects: [{\"key\": \"value\"}, …]");
        var d = new RunData();
        foreach (var item in doc.RootElement.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.Object) throw new DataException("Every item of the JSON array must be an object");
            var row = new Dictionary<string, JsonElement>();
            foreach (var p in item.EnumerateObject())
            {
                row[p.Name] = p.Value.Clone();
                if (!d.Columns.Contains(p.Name)) d.Columns.Add(p.Name);
            }
            d.Rows.Add(row);
        }
        return d;
    }

    /// RFC 4180: comma-separated, "quoted" fields may hold commas, line breaks and "" for a quote. First line = names.
    public static RunData FromCsv(string text)
    {
        text = text.TrimStart('﻿');
        var records = new List<List<string>>();
        var field = new StringBuilder();
        var rec = new List<string>();
        bool quoted = false, any = false;
        for (int i = 0; i < text.Length; i++)
        {
            var c = text[i];
            if (quoted)
            {
                if (c == '"')
                {
                    if (i + 1 < text.Length && text[i + 1] == '"') { field.Append('"'); i++; }
                    else quoted = false;
                }
                else field.Append(c);
                continue;
            }
            switch (c)
            {
                case '"' when field.Length == 0: quoted = true; any = true; break;
                case ',': rec.Add(field.ToString()); field.Clear(); any = true; break;
                case '\r': break;
                case '\n':
                    rec.Add(field.ToString()); field.Clear();
                    if (any || rec.Count > 1 || rec[0].Length > 0) records.Add(rec);
                    rec = new(); any = false;
                    break;
                default: field.Append(c); any = true; break;
            }
        }
        if (quoted) throw new DataException("The CSV file has a quote that is never closed");
        if (any || field.Length > 0) { rec.Add(field.ToString()); records.Add(rec); }
        var d = new RunData();
        if (records.Count == 0) return d;
        d.Columns.AddRange(records[0].Select(h => h.Trim()));
        foreach (var r in records.Skip(1))
        {
            var row = new Dictionary<string, JsonElement>();
            for (int i = 0; i < d.Columns.Count; i++)
                row[d.Columns[i]] = JsonSerializer.SerializeToElement(i < r.Count ? r[i] : "");
            d.Rows.Add(row);
        }
        return d;
    }

    /// The row for an iteration; past the end the last row repeats (Postman).
    public Dictionary<string, JsonElement>? Row(int iteration) => Rows.Count == 0 ? null : Rows[Math.Min(iteration, Rows.Count - 1)];

    /// The row as JSON for scripts (pm.iterationData).
    public string? RowJson(int iteration) => Row(iteration) is { } r ? JsonSerializer.Serialize(r) : null;

    /// The row as text values for {{variables}}: strings as they are, other values as JSON.
    public static Dictionary<string, string> Text(Dictionary<string, JsonElement>? row) =>
        row == null ? new() : row.ToDictionary(p => p.Key, p => p.Value.ValueKind switch
        {
            JsonValueKind.String => p.Value.GetString() ?? "",
            JsonValueKind.Null or JsonValueKind.Undefined => "",
            _ => p.Value.GetRawText(),
        });
}
