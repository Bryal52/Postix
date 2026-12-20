using System.Text;

namespace Postix.Core;

public sealed class CurlException(string message) : Exception(message);

/// curl command ⇄ RequestSpec. A pasted curl never reads local files: `-d @file` becomes a binary body
/// with the path shown, `-F x=@file` a form-data file row; files are read only on Send.
public static class Curl
{
    /// Turns Windows "Copy as cURL (cmd)" and PowerShell line breaks into bash-style input.
    public static string Normalize(string input)
    {
        var s = input.Replace("\r\n", "\n").Trim();
        if (s.Contains("^\"") || s.Contains("^\n"))
        {
            var sb = new StringBuilder();
            for (int i = 0; i < s.Length; i++)
            {
                if (s[i] == '^' && i + 1 < s.Length)
                {
                    i++;
                    if (s[i] == '\n') { sb.Append(' '); continue; }
                    sb.Append(s[i] == '"' ? '\u0001' : s[i]);   // ^" is a literal quote mark of cmd's own quoting
                    continue;
                }
                sb.Append(s[i]);
            }
            // cmd quoting: "..." groups, \u0001 is a quote inside; turn into bash single quotes
            s = sb.ToString().Replace("\u0001", "\"");
        }
        s = s.Replace("`\n", " ").Replace("\\\n", " ");
        return s;
    }

    public static List<string> Tokenize(string input)
    {
        var t = new List<string>();
        var cur = new StringBuilder();
        bool inTok = false;
        var s = input;
        for (int i = 0; i < s.Length; i++)
        {
            var c = s[i];
            if (char.IsWhiteSpace(c)) { if (inTok) { t.Add(cur.ToString()); cur.Clear(); inTok = false; } continue; }
            inTok = true;
            if (c == '\'')
            {
                int j = s.IndexOf('\'', i + 1);
                if (j < 0) throw new CurlException("Unclosed quote");
                cur.Append(s, i + 1, j - i - 1); i = j;
            }
            else if (c == '$' && i + 1 < s.Length && s[i + 1] == '\'')
            {
                int j = i + 2;
                var bytes = new List<byte>();
                void Flush() { if (bytes.Count > 0) { cur.Append(Encoding.UTF8.GetString(bytes.ToArray())); bytes.Clear(); } }
                for (; j < s.Length && s[j] != '\''; j++)
                {
                    if (s[j] == '\\' && j + 1 < s.Length)
                    {
                        var e = s[++j];
                        if (e == 'x' && j + 2 < s.Length && Uri.IsHexDigit(s[j + 1]) && Uri.IsHexDigit(s[j + 2]))
                        { bytes.Add(Convert.ToByte(s.Substring(j + 1, 2), 16)); j += 2; continue; }
                        Flush();
                        cur.Append(e switch { 'n' => '\n', 't' => '\t', 'r' => '\r', '0' => '\0', _ => e });
                    }
                    else { Flush(); cur.Append(s[j]); }
                }
                Flush();
                if (j >= s.Length) throw new CurlException("Unclosed quote");
                i = j;
            }
            else if (c == '"')
            {
                int j = i + 1;
                for (; j < s.Length && s[j] != '"'; j++)
                {
                    if (s[j] == '\\' && j + 1 < s.Length && "\"\\$`\n".Contains(s[j + 1])) { j++; if (s[j] != '\n') cur.Append(s[j]); }
                    else cur.Append(s[j]);
                }
                if (j >= s.Length) throw new CurlException("Unclosed quote");
                i = j;
            }
            else if (c == '\\' && i + 1 < s.Length) { cur.Append(s[++i]); }
            else cur.Append(c);
        }
        if (inTok) t.Add(cur.ToString());
        return t;
    }

    static readonly Dictionary<char, string> Short = new()
    {
        ['X'] = "--request", ['H'] = "--header", ['d'] = "--data", ['F'] = "--form", ['u'] = "--user", ['A'] = "--user-agent",
        ['e'] = "--referer", ['b'] = "--cookie", ['m'] = "--max-time", ['o'] = "--output", ['x'] = "--proxy", ['T'] = "--upload-file",
        ['E'] = "--cert", ['K'] = "--config", ['w'] = "--write-out", ['c'] = "--cookie-jar", ['r'] = "--range", ['U'] = "--proxy-user",
        ['k'] = "--insecure", ['L'] = "--location", ['G'] = "--get", ['I'] = "--head", ['i'] = "--include", ['s'] = "--silent",
        ['S'] = "--show-error", ['v'] = "--verbose", ['f'] = "--fail", ['N'] = "--no-buffer", ['g'] = "--globoff", ['4'] = "--ipv4", ['6'] = "--ipv6",
    };
    static readonly HashSet<string> WithValue = new()
    {
        "--request", "--header", "--data", "--data-raw", "--data-ascii", "--data-binary", "--data-urlencode", "--json", "--form", "--form-string",
        "--user", "--user-agent", "--referer", "--cookie", "--max-time", "--output", "--proxy", "--upload-file", "--cert", "--key", "--cacert",
        "--config", "--write-out", "--cookie-jar", "--range", "--proxy-user", "--url", "--oauth2-bearer", "--connect-timeout", "--retry",
        "--resolve", "--connect-to", "--unix-socket", "--aws-sigv4", "--limit-rate", "--max-redirs", "--socks5", "--socks5-hostname",
    };
    static readonly HashSet<string> Notable = new() { "--proxy", "--upload-file", "--cert", "--key", "--cacert", "--config", "--unix-socket", "--resolve", "--connect-to", "--aws-sigv4", "--proxy-user", "--socks5", "--socks5-hostname" };

    public sealed record Parsed(RequestSpec Spec, List<string> Warnings);

    public static Parsed Parse(string input)
    {
        var text = Normalize(input);
        if (text.Length == 0) throw new CurlException("Paste a curl command");
        var tokens = Tokenize(text);
        if (tokens.Count == 0 || !tokens[0].Equals("curl", StringComparison.OrdinalIgnoreCase) && !tokens[0].EndsWith("curl.exe", StringComparison.OrdinalIgnoreCase))
            throw new CurlException("The command must start with curl");

        var spec = new RequestSpec();
        spec.Settings.FollowRedirects = false;   // curl follows redirects only with -L
        var warnings = new List<string>();
        string? method = null, url = null, userAgent = null, referer = null, binaryPath = null;
        var headers = new List<KV>();
        var data = new List<string>();
        var urlencoded = new List<KV>();
        var forms = new List<KV>();
        var cookies = new List<string>();
        bool get = false, head = false, json = false;

        void Flag(string flag, string v)
        {
            switch (flag)
            {
                case "--request": method = v.ToUpperInvariant(); break;
                case "--header":
                    {
                        var i = v.IndexOf(':');
                        if (i <= 0) { if (v.EndsWith(';')) headers.Add(new(v.TrimEnd(';').Trim(), "")); else warnings.Add($"Skipped header without ':': {v}"); break; }
                        headers.Add(new(v[..i].Trim(), v[(i + 1)..].Trim()));
                        break;
                    }
                case "--data" or "--data-ascii" or "--data-binary":
                    if (v.StartsWith('@')) binaryPath = v[1..]; else data.Add(flag == "--data-binary" ? v : v.Replace("\r", "").Replace("\n", ""));
                    break;
                case "--data-raw": data.Add(v); break;
                case "--json":
                    json = true;
                    if (v.StartsWith('@')) binaryPath = v[1..]; else data.Add(v);
                    break;
                case "--data-urlencode":
                    {
                        var eq = v.IndexOf('=');
                        if (eq < 0) urlencoded.Add(new("", v)); else urlencoded.Add(new(v[..eq], v[(eq + 1)..]));
                        break;
                    }
                case "--form" or "--form-string":
                    {
                        var eq = v.IndexOf('=');
                        if (eq < 0) { warnings.Add($"Skipped a form field without '=': {v}"); break; }
                        var val = v[(eq + 1)..];
                        var isFile = flag == "--form" && val.StartsWith('@');
                        if (isFile) val = val[1..].Split(';')[0];
                        forms.Add(new(v[..eq], val, true, isFile));
                        break;
                    }
                case "--user":
                    spec.Auth.Type = AuthType.basic;
                    var c = v.IndexOf(':');
                    spec.Auth.Username = c < 0 ? v : v[..c]; spec.Auth.Password = c < 0 ? "" : v[(c + 1)..];
                    break;
                case "--oauth2-bearer": spec.Auth.Type = AuthType.bearer; spec.Auth.Token = v; break;
                case "--user-agent": userAgent = v; break;
                case "--referer": referer = v; break;
                case "--cookie": if (v.Contains('=')) cookies.Add(v); else warnings.Add($"Cookie file '{v}' is ignored"); break;
                case "--max-time": if (double.TryParse(v, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var sec)) spec.Settings.TimeoutMs = (int)(sec * 1000); break;
                case "--url": url = v; break;
                default:
                    if (Notable.Contains(flag)) warnings.Add($"{flag} is not supported and was ignored");
                    break;
            }
        }

        for (int i = 1; i < tokens.Count; i++)
        {
            var tok = tokens[i];
            if (tok.StartsWith("--"))
            {
                string flag = tok, val = "";
                var eq = tok.IndexOf('=');
                bool inline = eq > 0 && WithValue.Contains(tok[..eq]);
                if (inline) { flag = tok[..eq]; val = tok[(eq + 1)..]; }
                switch (flag)
                {
                    case "--insecure": spec.Settings.VerifySsl = false; continue;
                    case "--location": spec.Settings.FollowRedirects = true; continue;
                    case "--get": get = true; continue;
                    case "--head": head = true; continue;
                }
                if (WithValue.Contains(flag))
                {
                    if (!inline) { if (i + 1 >= tokens.Count) throw new CurlException($"Flag {flag} has no value"); val = tokens[++i]; }
                    Flag(flag, val);
                }
                continue;
            }
            if (tok.StartsWith('-') && tok.Length > 1)
            {
                for (int k = 1; k < tok.Length; k++)
                {
                    if (!Short.TryGetValue(tok[k], out var flag)) continue;
                    if (WithValue.Contains(flag))
                    {
                        string val;
                        if (k + 1 < tok.Length) val = tok[(k + 1)..];
                        else { if (i + 1 >= tokens.Count) throw new CurlException($"Flag -{tok[k]} has no value"); val = tokens[++i]; }
                        Flag(flag, val);
                        break;
                    }
                    switch (flag)
                    {
                        case "--insecure": spec.Settings.VerifySsl = false; break;
                        case "--location": spec.Settings.FollowRedirects = true; break;
                        case "--get": get = true; break;
                        case "--head": head = true; break;
                    }
                }
                continue;
            }
            url ??= tok;
        }
        if (url == null) throw new CurlException("The command has no URL");

        if (userAgent != null) headers.Add(new("User-Agent", userAgent));
        if (referer != null) headers.Add(new("Referer", referer));
        if (cookies.Count > 0) headers.Add(new("Cookie", string.Join("; ", cookies)));
        if (json)
        {
            if (!headers.Any(h => h.Key.Equals("Content-Type", StringComparison.OrdinalIgnoreCase))) headers.Add(new("Content-Type", "application/json"));
            if (!headers.Any(h => h.Key.Equals("Accept", StringComparison.OrdinalIgnoreCase))) headers.Add(new("Accept", "application/json"));
        }
        // Kept for display, off: they are computed on Send
        foreach (var h in headers.Where(h => h.Key.Equals("Content-Length", StringComparison.OrdinalIgnoreCase) || h.Key.Equals("Accept-Encoding", StringComparison.OrdinalIgnoreCase)))
            h.Enabled = false;
        var auth = headers.FirstOrDefault(h => h.Enabled && h.Key.Equals("Authorization", StringComparison.OrdinalIgnoreCase));
        spec.Headers = headers;

        var contentType = headers.FirstOrDefault(h => h.Enabled && h.Key.Equals("Content-Type", StringComparison.OrdinalIgnoreCase))?.Value.ToLowerInvariant() ?? "";
        var hasBody = data.Count > 0 || urlencoded.Count > 0 || forms.Count > 0 || binaryPath != null;
        if (get && (data.Count > 0 || urlencoded.Count > 0))
        {
            var q = string.Join("&", data.Concat(urlencoded.Select(u => u.Key.Length == 0 ? Uri.EscapeDataString(u.Value) : u.Key + "=" + Uri.EscapeDataString(u.Value))));
            url += (url.Contains('?') ? "&" : "?") + q;
            hasBody = forms.Count > 0 || binaryPath != null;
            data.Clear(); urlencoded.Clear();
        }
        spec.Url = url;
        spec.Method = method ?? (head ? "HEAD" : hasBody && !get ? "POST" : "GET");

        if (forms.Count > 0) { spec.Body.Mode = BodyMode.formdata; spec.Body.Form = forms; RemoveHeader(spec, "Content-Type", onlyIf: "multipart/form-data"); }
        else if (binaryPath != null) { spec.Body.Mode = BodyMode.binary; spec.Body.BinaryPath = binaryPath; }
        else if (urlencoded.Count > 0 && data.Count == 0) { spec.Body.Mode = BodyMode.urlencoded; spec.Body.Urlencoded = urlencoded; }
        else if (data.Count > 0 || urlencoded.Count > 0)
        {
            var raw = string.Join("&", data.Concat(urlencoded.Select(u => u.Key + "=" + Uri.EscapeDataString(u.Value))));
            var t = raw.TrimStart();
            bool looksJson = t.StartsWith('{') || t.StartsWith('[');
            if (contentType.Contains("x-www-form-urlencoded") || (contentType.Length == 0 && !looksJson && raw.Contains('=') && !raw.Contains('\n')))
            {
                spec.Body.Mode = BodyMode.urlencoded;
                spec.Body.Urlencoded = raw.Split('&').Where(p => p.Length > 0).Select(p =>
                {
                    var eq = p.IndexOf('=');
                    string Dec(string x) { try { return Uri.UnescapeDataString(x.Replace('+', ' ')); } catch { return x; } }
                    return eq < 0 ? new KV(Dec(p), "") : new KV(Dec(p[..eq]), Dec(p[(eq + 1)..]));
                }).ToList();
            }
            else
            {
                spec.Body.Mode = BodyMode.raw;
                spec.Body.Raw = raw;
                spec.Body.Language = contentType.Contains("json") || (contentType.Length == 0 && looksJson) ? RawLanguage.json
                    : contentType.Contains("xml") ? RawLanguage.xml : contentType.Contains("html") ? RawLanguage.html
                    : contentType.Contains("javascript") ? RawLanguage.javascript : contentType.Length == 0 ? RawLanguage.text : RawLanguage.text;
                if (spec.Body.Language == RawLanguage.json && JsonFormat.IsValid(raw)) spec.Body.Raw = JsonFormat.Pretty(raw);
            }
        }
        _ = auth;
        return new(spec, warnings);
    }

    static void RemoveHeader(RequestSpec s, string name, string onlyIf)
    {
        s.Headers.RemoveAll(h => h.Key.Equals(name, StringComparison.OrdinalIgnoreCase) && h.Value.StartsWith(onlyIf, StringComparison.OrdinalIgnoreCase) && !h.Value.Contains("boundary="));
    }

    public static bool LooksLikeCurl(string text) => text.TrimStart().StartsWith("curl ", StringComparison.OrdinalIgnoreCase) || text.TrimStart().StartsWith("curl.exe ", StringComparison.OrdinalIgnoreCase);

    // MARK: Export

    public static string Quote(string s) => "'" + s.Replace("'", "'\\''") + "'";

    /// The request as a curl command, safe to paste into a shell: odd methods quoted, text form fields as
    /// --form-string (with -F a value "@/path" would upload that file), a URL starting with "-" after --url.
    public static string Export(RequestSpec spec)
    {
        var lines = new List<string> { "curl " + (spec.Url.StartsWith('-') ? "--url " : "") + Quote(spec.Url) };
        var hasBody = spec.Body.Mode != BodyMode.none;
        if (!((spec.Method == "GET" && !hasBody) || (spec.Method == "POST" && hasBody)))
            lines.Add("-X " + (Http.IsToken(spec.Method) ? spec.Method : Quote(spec.Method)));
        foreach (var h in spec.Headers.Where(h => h.Enabled && h.Key.Length > 0)) lines.Add("-H " + Quote($"{h.Key}: {h.Value}"));
        switch (spec.Auth.Type)
        {
            case AuthType.bearer: lines.Add("-H " + Quote("Authorization: Bearer " + spec.Auth.Token)); break;
            case AuthType.basic: lines.Add("-u " + Quote(spec.Auth.Username + ":" + spec.Auth.Password)); break;
            case AuthType.apikey when spec.Auth.ApiInHeader && spec.Auth.ApiKey.Length > 0: lines.Add("-H " + Quote($"{spec.Auth.ApiKey}: {spec.Auth.ApiValue}")); break;
            case AuthType.digest: lines.Add("--digest -u " + Quote(spec.Auth.Username + ":" + spec.Auth.Password)); break;
            case AuthType.ntlm:
                lines.Add("--ntlm -u " + Quote((spec.Auth.NtlmDomain.Length > 0 ? spec.Auth.NtlmDomain + "\\" : "") + spec.Auth.Username + ":" + spec.Auth.Password)); break;
            case AuthType.jwt when spec.Auth.JwtInHeader: lines.Add("-H " + Quote(("Authorization: " + spec.Auth.JwtHeaderPrefix.Trim() + " <JWT signed on send>").Replace(":  <", ": <"))); break;
            case AuthType.awsv4:
                lines.Add("--aws-sigv4 " + Quote($"aws:amz:{spec.Auth.AwsRegion}:{spec.Auth.AwsService}"));
                lines.Add("-u " + Quote(spec.Auth.AwsAccessKey + ":" + spec.Auth.AwsSecretKey));
                if (spec.Auth.AwsSessionToken.Length > 0) lines.Add("-H " + Quote("X-Amz-Security-Token: " + spec.Auth.AwsSessionToken));
                break;
            case AuthType.oauth2: lines.Add("-H " + Quote($"Authorization: {spec.Auth.OAuthHeaderPrefix} <OAuth 2.0 token>")); break;
        }
        bool HasHeader(string n) => spec.Headers.Any(h => h.Enabled && h.Key.Equals(n, StringComparison.OrdinalIgnoreCase));
        var b = spec.Body;
        switch (b.Mode)
        {
            case BodyMode.raw:
                if (!HasHeader("Content-Type")) lines.Add("-H " + Quote("Content-Type: " + Body.ContentType(b.Language)));
                lines.Add("--data-raw " + Quote(b.Raw));
                break;
            case BodyMode.urlencoded:
                foreach (var f in b.Urlencoded.Where(f => f.Enabled && f.Key.Length > 0)) lines.Add("--data-urlencode " + Quote($"{f.Key}={f.Value}"));
                break;
            case BodyMode.formdata:
                foreach (var f in b.Form.Where(f => f.Enabled && f.Key.Length > 0))
                    lines.Add(f.IsFile ? "-F " + Quote($"{f.Key}=@{f.Value}") : "--form-string " + Quote($"{f.Key}={f.Value}"));
                break;
            case BodyMode.binary:
                if (b.BinaryPath.Length > 0) lines.Add("--data-binary " + Quote("@" + b.BinaryPath));
                break;
            case BodyMode.graphql:
                if (!HasHeader("Content-Type")) lines.Add("-H " + Quote("Content-Type: application/json"));
                lines.Add("--data-raw " + Quote(Http.GraphqlBody(b.GraphqlQuery, b.GraphqlVariables)));
                break;
        }
        if (!spec.Settings.VerifySsl) lines.Add("-k");
        if (spec.Settings.FollowRedirects) lines.Add("-L");
        if (spec.Settings.TimeoutMs is int t) lines.Add("-m " + (t / 1000.0).ToString(System.Globalization.CultureInfo.InvariantCulture));
        return string.Join(" \\\n  ", lines);
    }
}
