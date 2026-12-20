using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Postix.Core;

/// A gRPC request as the documentation shows it (filled from RequestSpec.Grpc when the app has it).
public sealed class DocsGrpc
{
    public string Url = "";
    /// "package.Service/Method"
    public string Method = "";
    /// "reflection", "protoFile" or "descriptorSet"
    public string Source = "reflection";
    public string ProtoPath = "";
    public double Timeout;
    public List<KV> Metadata = new();
    public string Message = "";
}

/// One self-contained HTML page documenting a collection (the same page as CollectionDocs.swift):
/// for whoever builds the app on top of the API. Offline (no CDN, no web fonts), light and dark, printable.
/// Secrets never reach it: Secret variables, auth passwords, tokens and keys, cookie values and fields that look like secrets are hidden.
public static class CollectionDocs
{
    public sealed class Options
    {
        /// Shown in the header; with FillValues, its values replace {{variables}}.
        public RequestEnvironment? Environment;
        /// Replace {{variables}} with values from the environment, collection variables and globals.
        /// Secret and secret-looking variables are never filled.
        public bool FillValues;
        public List<EnvVariable> Globals = new();
        public DateTime Generated = DateTime.Now;
        public List<SnippetLanguage> Languages = new() { SnippetLanguage.curl, SnippetLanguage.javaHttpClient, SnippetLanguage.jsFetch, SnippetLanguage.pythonRequests };
    }

    /// The gRPC side of a request, or null for HTTP. Reads RequestSpec.Grpc by name, so this file doesn't depend on it.
    public static Func<RequestSpec, DocsGrpc?> GrpcOf = spec =>
    {
        var g = spec.GetType().GetProperty("Grpc")?.GetValue(spec);
        if (g == null) return null;
        object? P(string n) => g.GetType().GetProperty(n)?.GetValue(g);
        var d = new DocsGrpc
        {
            Url = P("Url") as string ?? "",
            Method = P("Method") as string ?? "",
            Source = P("Source")?.ToString() ?? "reflection",
            ProtoPath = P("ProtoPath") as string ?? "",
            Message = P("Message") as string ?? "",
        };
        if (P("Timeout") is { } t) try { d.Timeout = Convert.ToDouble(t, CultureInfo.InvariantCulture); } catch { }
        if (P("Metadata") is IEnumerable<KV> md) d.Metadata = md.ToList();
        return d;
    };

    public static string FileName(RequestCollection c)
    {
        var safe = c.Name.Replace("/", "-").Replace(":", "-").Trim();
        return $"{(safe.Length == 0 ? "Collection" : safe)} – API docs.html";
    }

    public static string Html(RequestCollection c, Options? options = null) => new Builder(c, options ?? new Options()).Page();

    // MARK: Secrets

    static readonly string[] SecretWords = { "token", "secret", "password", "passwd", "pwd", "apikey", "api_key", "api-key", "private",
        "credential", "session", "cookie", "auth", "signature", "cvv", "cvc", "pin", "pan", "cardnumber", "card_number", "card-number", "otp" };

    /// A name (variable, header, field) whose value must never be shown.
    public static bool LooksSecret(string name)
    {
        var n = name.ToLowerInvariant();
        if (n is "pin" or "pan" or "otp") return true;
        return SecretWords.Where(w => w.Length > 3).Any(n.Contains);
    }

    public const string Hidden = "<hidden>";
    static readonly Regex VarRef = new(@"^\s*\{\{\s*[^{}]+\s*\}\}\s*$");
    static readonly Regex AnyVar = new(@"\{\{\s*([^{}]+?)\s*\}\}");

    /// `{{name}}` and nothing else: safe to show, it's only a reference.
    public static bool IsReference(string v) => VarRef.IsMatch(v);

    /// The value for a secret-looking name: its {{reference}} if that's all it is, otherwise hidden.
    public static string Guarded(string value) => value.Length == 0 ? "" : IsReference(value) ? value.Trim() : Hidden;

    public static List<string> Variables(string s) => AnyVar.Matches(s).Select(m => m.Groups[1].Value).ToList();

    static readonly Regex JsonPair = new(@"(""((?:[^""\\]|\\.)*)"")(\s*:\s*)(""(?:[^""\\]|\\.)*""|-?\d[\d.eE+\-]*)");

    /// JSON text with the values of secret-looking keys hidden; key order and layout kept.
    public static string MaskJson(string s) => JsonPair.Replace(s, m =>
    {
        var key = m.Groups[2].Value;
        var value = m.Groups[4].Value;
        var o = m.Groups[1].Value + m.Groups[3].Value;
        if (!LooksSecret(key)) return o + value;
        var inner = value.StartsWith('"') ? value[1..^1] : value;
        return o + (IsReference(inner) || inner.Length == 0 ? value : $"\"{Hidden}\"");
    });

    /// A header whose value is a credential.
    public static bool IsSecretHeader(string name)
    {
        var n = name.ToLowerInvariant();
        return new[] { "authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key", "api-key", "apikey" }.Contains(n) || LooksSecret(n);
    }

    // MARK: Query params as written (no decoding), like RequestSpec.params on the Mac

    internal static List<KV> RawParams(string url)
    {
        var q = url.IndexOf('?');
        if (q < 0) return new();
        var query = url[(q + 1)..];
        var hash = query.IndexOf('#');
        if (hash >= 0) query = query[..hash];
        return query.Split('&', StringSplitOptions.RemoveEmptyEntries).Select(part =>
        {
            var eq = part.IndexOf('=');
            return eq < 0 ? new KV(part, "") : new KV(part[..eq], part[(eq + 1)..]);
        }).ToList();
    }

    internal static string WithRawParams(string url, List<KV> rows)
    {
        var b = url;
        var hash = "";
        var h = b.IndexOf('#');
        if (h >= 0) { hash = b[h..]; b = b[..h]; }
        var q = b.IndexOf('?');
        if (q >= 0) b = b[..q];
        var query = string.Join("&", rows.Where(r => r.Enabled && !(r.Key.Length == 0 && r.Value.Length == 0)).Select(r => $"{r.Key}={r.Value}"));
        return b + (query.Length == 0 ? "" : "?" + query) + hash;
    }

    internal static string AuthTitle(Auth a) => a.Type.ToString() switch
    {
        "none" => "No Auth", "bearer" => "Bearer Token", "basic" => "Basic Auth", "apikey" => "API Key", "oauth2" => "OAuth 2.0",
        "digest" => "Digest Auth", "awsv4" => "AWS Signature", "jwt" => "JWT Bearer", "ntlm" => "NTLM Authentication", var x => x,
    };

    // MARK: - Page builder

    sealed class Builder
    {
        readonly RequestCollection collection;
        readonly Options options;
        /// What {{name}} may become (secrets left out).
        readonly Dictionary<string, string> values;
        /// Every variable name that must stay a {{reference}}.
        readonly HashSet<string> protectedNames;
        int requestCount;

        public Builder(RequestCollection c, Options o)
        {
            collection = c; options = o;
            var prot = new HashSet<string>();
            var vals = new Dictionary<string, string>();
            void Take(string key, string value, bool secret)
            {
                if (secret || LooksSecret(key)) { prot.Add(key); vals.Remove(key); return; }
                vals[key] = value;
            }
            // Postman's precedence: environment over collection over globals.
            foreach (var g in o.Globals.Where(g => g.Enabled && g.Key.Length > 0)) Take(g.Key, g.Value, g.Type == EnvValueType.secret);
            foreach (var v in c.Variables.Where(v => v.Enabled && v.Key.Length > 0)) Take(v.Key, v.Value, false);
            foreach (var e in (o.Environment?.Values ?? new()).Where(e => e.Enabled && e.Key.Length > 0)) Take(e.Key, e.Value, e.Type == EnvValueType.secret);
            // Variables used inside credentials are never filled, whatever their type.
            foreach (var n in c.AllNodes().Where(n => !n.IsFolder && n.Spec != null))
            {
                var a = n.Spec!.Auth;
                foreach (var s in new[] { a.Token, a.Username, a.Password, a.ApiValue, a.OAuthClientId, a.OAuthClientSecret, a.AwsAccessKey, a.AwsSecretKey })
                    foreach (var v in Variables(s)) prot.Add(v);
            }
            foreach (var p in prot) vals.Remove(p);
            values = o.FillValues ? vals : new();
            protectedNames = prot;
        }

        string Fill(string s)
        {
            if (values.Count == 0 || !s.Contains("{{")) return s;
            var output = s;
            foreach (var name in Variables(s))
            {
                if (!values.TryGetValue(name, out var v)) continue;
                output = output.Replace("{{" + name + "}}", v).Replace("{{ " + name + " }}", v);
            }
            return output;
        }

        static string E(string s) => Markdown.Escape(s);

        static readonly Regex VarPattern = new(@"\{\{\s*[^{}]+?\s*\}\}");

        /// Text with {{variables}} marked up (escaped).
        string WithVars(string s)
        {
            var filled = Fill(s);
            var sb = new StringBuilder();
            var last = 0;
            foreach (Match m in VarPattern.Matches(filled))
            {
                sb.Append(E(filled[last..m.Index]));
                sb.Append("<span class=\"var\">").Append(E(m.Value)).Append("</span>");
                last = m.Index + m.Length;
            }
            return sb + E(filled[last..]);
        }

        // MARK: Safe copy of a request

        /// The request as documentation may show it: credentials replaced, secret-looking values hidden.
        static RequestSpec Safe(RequestSpec spec)
        {
            var s = spec.Copy();
            foreach (var h in s.Headers) if (IsSecretHeader(h.Key)) h.Value = Guarded(h.Value);
            var ps = RawParams(s.Url);
            if (ps.Any(p => LooksSecret(p.Key)))
            {
                foreach (var p in ps) if (LooksSecret(p.Key)) p.Value = Guarded(p.Value);
                s.Url = WithRawParams(s.Url, ps);
            }
            foreach (var p in s.Body.Urlencoded) if (LooksSecret(p.Key)) p.Value = Guarded(p.Value);
            foreach (var p in s.Body.Form) if (LooksSecret(p.Key) && !p.IsFile) p.Value = Guarded(p.Value);
            if (s.Body.Mode == BodyMode.raw) s.Body.Raw = MaskJson(s.Body.Raw);
            if (s.Body.Mode == BodyMode.graphql) s.Body.GraphqlVariables = MaskJson(s.Body.GraphqlVariables);
            var a = s.Auth;
            static string Cred(string v, string placeholder) => IsReference(v) ? v.Trim() : (v.Length == 0 ? "" : placeholder);
            a.Token = Cred(a.Token, "<token>");
            a.Username = Cred(a.Username, "<username>");
            a.Password = Cred(a.Password, "<password>");
            a.ApiValue = Cred(a.ApiValue, "<api-key>");
            a.OAuthClientId = Cred(a.OAuthClientId, "<client-id>");
            a.OAuthClientSecret = Cred(a.OAuthClientSecret, "<client-secret>");
            a.AwsAccessKey = Cred(a.AwsAccessKey, "<access-key>");
            a.AwsSecretKey = Cred(a.AwsSecretKey, "<secret-key>");
            switch (a.Type.ToString())
            {
                case "none" or "bearer" or "basic" or "apikey" or "oauth2" or "digest" or "awsv4": break;
                case "jwt":
                    // The signed token is made from a secret: show where it goes, never the token.
                    var inHeader = a.GetType().GetProperty("JwtInHeader")?.GetValue(a) as bool? ?? true;
                    var prefix = (a.GetType().GetProperty("JwtHeaderPrefix")?.GetValue(a) as string ?? "Bearer").Trim();
                    s.Auth = new Auth();
                    if (inHeader && !s.Headers.Any(h => h.Key.Equals("Authorization", StringComparison.OrdinalIgnoreCase)))
                        s.Headers.Add(new KV("Authorization", prefix.Length == 0 ? "<JWT>" : prefix + " <JWT>"));
                    break;
                default: s.Auth = new Auth(); break;   // NTLM and anything newer: no credentials in the docs
            }
            return s;
        }

        // MARK: Page

        public string Page()
        {
            var tree = NavTree(collection.Items);
            var main = Sections(collection.Items, 0);
            var date = options.Generated.ToString("d MMM yyyy, HH:mm", CultureInfo.InvariantCulture);
            var meta = new List<string> { $"Generated {E(date)}", $"{requestCount} request{(requestCount == 1 ? "" : "s")}" };
            if (options.Environment is { } env)
                meta.Add($"Environment: <b>{E(env.Name)}</b>" + (options.FillValues ? " · values filled in" : ""));
            var title = collection.Name.Length == 0 ? "Collection" : collection.Name;
            var desc = collection.Desc.Length == 0 ? "" : $"<div class=\"md\">{Markdown.Html(collection.Desc)}</div>";
            return $$"""
            <!DOCTYPE html>
            <html lang="en">
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="generator" content="Postix">
            <title>{{E(title)}} — API documentation</title>
            <style>{{Css}}</style>
            </head>
            <body>
            <aside id="nav">
              <div class="brand"><span class="logo"></span><span>{{E(title)}}</span></div>
              <div class="search"><input id="q" type="search" placeholder="Search requests…" autocomplete="off" spellcheck="false"></div>
              <nav id="tree">{{tree}}</nav>
              <p id="nothing" hidden>Nothing found</p>
              <div class="foot">Made with Postix</div>
            </aside>
            <main id="main">
              <header class="doc-head">
                <h1>{{E(title)}}</h1>
                <div class="meta">{{string.Join(" <span class=\"dot\">·</span> ", meta)}}</div>
                {{desc}}
                {{VariablesSection()}}
                <p class="note">Credentials are not included: tokens, passwords, keys, cookies and fields that look like secrets are shown as <code>&lt;hidden&gt;</code> or as their <span class="var">{{"{{"}}variable{{"}}"}}</span>.</p>
              </header>
              {{main}}
            </main>
            <script>{{Js}}</script>
            </body>
            </html>
            """;
        }

        string VariablesSection()
        {
            var rows = new List<(string, string, string)>();
            var envKeys = (options.Environment?.Values ?? new()).Where(v => v.Enabled).Select(v => v.Key).ToHashSet();
            foreach (var v in collection.Variables.Where(v => v.Enabled && v.Key.Length > 0))
            {
                var over = envKeys.Contains(v.Key) ? " · overridden by " + (options.Environment?.Name ?? "") : "";
                rows.Add((v.Key, Value(v.Key, v.Value, false), "Collection" + over));
            }
            if (options.Environment is { } env)
                foreach (var v in env.Values.Where(v => v.Enabled && v.Key.Length > 0))
                    rows.Add((v.Key, Value(v.Key, v.Value, v.Type == EnvValueType.secret), env.Name));
            if (rows.Count == 0) return "";
            var body = string.Concat(rows.Select(r => $"<tr><td><code>{E(r.Item1)}</code></td><td>{r.Item2}</td><td class=\"dim\">{E(r.Item3)}</td></tr>"));
            return $"<details class=\"vars\"{(options.FillValues ? " open" : "")}><summary>Variables ({rows.Count})</summary>\n"
                + $"<table><thead><tr><th>Name</th><th>Value</th><th>From</th></tr></thead><tbody>{body}</tbody></table></details>";
        }

        string Value(string key, string v, bool secret)
        {
            if (secret || protectedNames.Contains(key) || LooksSecret(key)) return "<span class=\"secret\">secret</span>";
            return options.FillValues ? $"<code>{E(v)}</code>" : "<span class=\"dim\">filled in by your environment</span>";
        }

        string NavTree(List<Node> items)
        {
            var h = new StringBuilder("<ul>");
            foreach (var n in items)
            {
                if (n.IsFolder)
                {
                    h.Append($"<li class=\"nf\"><a class=\"fold\" href=\"#f-{Id(n.Id)}\">{E(n.Name)}</a>{NavTree(n.Items)}</li>");
                    continue;
                }
                var spec = n.Spec ?? new RequestSpec();
                if (GrpcOf(spec) is { } g)
                {
                    h.Append($"<li class=\"nr\" data-s=\"{E((n.Name + " grpc " + g.Url + " " + g.Method).ToLowerInvariant())}\"><a href=\"#r-{Id(n.Id)}\">")
                     .Append($"<span class=\"m m-grpc\">gRPC</span><span class=\"n\">{E(n.Name)}</span></a></li>");
                    continue;
                }
                var m = spec.Method.ToUpperInvariant();
                h.Append($"<li class=\"nr\" data-s=\"{E((n.Name + " " + m + " " + SafeUrl(spec.Url)).ToLowerInvariant())}\"><a href=\"#r-{Id(n.Id)}\">")
                 .Append($"<span class=\"m m-{MethodClass(m)}\">{E(Short(m))}</span><span class=\"n\">{E(n.Name)}</span></a></li>");
            }
            return h + "</ul>";
        }

        /// Ids as the Mac writes them (UUID upper case), so anchors match between the two apps.
        static string Id(Guid g) => g.ToString().ToUpperInvariant();

        string Sections(List<Node> items, int depth)
        {
            var h = new StringBuilder();
            foreach (var n in items)
            {
                if (n.IsFolder)
                {
                    var level = Math.Min(depth + 2, 3);
                    h.Append($"<section class=\"folder\" id=\"f-{Id(n.Id)}\"><h{level} class=\"fh\">{FolderIcon}{E(n.Name)}</h{level}>");
                    if (n.Desc.Length > 0) h.Append($"<div class=\"md\">{Markdown.Html(n.Desc)}</div>");
                    h.Append(Sections(n.Items, depth + 1)).Append("</section>");
                }
                else
                {
                    requestCount++;
                    h.Append(Request(n));
                }
            }
            return h.ToString();
        }

        string Request(Node r)
        {
            var spec0 = r.Spec ?? new RequestSpec();
            if (GrpcOf(spec0) is { } g) return Grpc(r, g);
            var s = Safe(spec0);
            var m = s.Method.ToUpperInvariant();
            var url = Fill(s.Url);
            var h = new StringBuilder($"<article class=\"req\" id=\"r-{Id(r.Id)}\" data-s=\"{E((r.Name + " " + m + " " + s.Url).ToLowerInvariant())}\">");
            h.Append($"<h3><span class=\"m m-{MethodClass(m)}\">{E(m)}</span>{E(r.Name)}</h3>");
            h.Append($"<div class=\"url\"><code>{WithVars(s.Url)}</code>{CopyButton(url)}</div>");
            if (r.Desc.Length > 0) h.Append($"<div class=\"md\">{Markdown.Html(r.Desc)}</div>");

            h.Append(AuthPart(s.Auth));
            // Path variables: Postman's /:id segments
            var pathVars = PathVariables(s.Url);
            if (pathVars.Count > 0) h.Append("<h4>Path variables</h4>").Append(Table(new[] { "Name" }, pathVars.Select(v => new[] { ":" + v }).ToList()));
            var ps = RawParams(s.Url).Where(p => p.Key.Length > 0).ToList();
            if (ps.Count > 0) h.Append("<h4>Query parameters</h4>").Append(Table(new[] { "Name", "Value" }, ps.Select(p => new[] { p.Key, p.Value }).ToList(), vars: true));
            var headers = s.Headers.Where(x => x.Enabled && x.Key.Length > 0).ToList();
            if (headers.Count > 0) h.Append("<h4>Headers</h4>").Append(Table(new[] { "Name", "Value" }, headers.Select(x => new[] { x.Key, x.Value }).ToList(), vars: true));
            h.Append(BodyPart(s.Body));
            h.Append(Snippets(s));
            if (r.Examples is { Count: > 0 } exs)
            {
                h.Append($"<h4>Examples <span class=\"count\">{exs.Count}</span></h4>");
                foreach (var ex in exs) h.Append(Example(ex));
            }
            return h + "</article>";
        }

        /// A gRPC call: address, method, metadata and the message; no HTTP code samples.
        string Grpc(Node r, DocsGrpc g)
        {
            var method = g.Method.Trim();
            var h = new StringBuilder($"<article class=\"req\" id=\"r-{Id(r.Id)}\" data-s=\"{E((r.Name + " grpc " + g.Url + " " + method).ToLowerInvariant())}\">");
            h.Append($"<h3><span class=\"m m-grpc\">gRPC</span>{E(r.Name)}</h3>");
            var target = method.Length == 0 ? g.Url : $"{g.Url}  ·  /{method}";
            h.Append($"<div class=\"url\"><code>{WithVars(g.Url)}{(method.Length == 0 ? "" : " <span class=\"dim\">·</span> /" + E(method))}</code>{CopyButton(Fill(target))}</div>");
            if (r.Desc.Length > 0) h.Append($"<div class=\"md\">{Markdown.Html(r.Desc)}</div>");
            var info = new List<string[]>();
            if (method.Length > 0)
            {
                var parts = method.Split('/', 2);
                if (parts.Length == 2) { info.Add(new[] { "Service", parts[0] }); info.Add(new[] { "Method", parts[1] }); }
                else info.Add(new[] { "Method", method });
            }
            var file = g.ProtoPath.Length == 0 ? "" : $" ({Path.GetFileName(g.ProtoPath)})";
            var src = g.Source switch { "protoFile" => ".proto file" + file, "descriptorSet" => "Descriptor set" + file, _ => "Server reflection" };
            info.Add(new[] { "Types from", src });
            var lower = g.Url.ToLowerInvariant();
            var tls = lower.StartsWith("grpcs://") || lower.StartsWith("https://");
            info.Add(new[] { "Transport", tls ? "TLS" : "Plaintext (h2c) unless the address says grpcs://" });
            if (g.Timeout > 0) info.Add(new[] { "Deadline", g.Timeout.ToString("G", CultureInfo.InvariantCulture) + " s" });
            h.Append("<h4>Call <span class=\"pill\">gRPC</span></h4>").Append(Table(new[] { "", "" }, info, head: false));
            var md = g.Metadata.Where(k => k.Enabled && k.Key.Length > 0).Select(k => new[] { k.Key, IsSecretHeader(k.Key) ? Guarded(k.Value) : k.Value }).ToList();
            if (md.Count > 0) h.Append("<h4>Metadata</h4>").Append(Table(new[] { "Name", "Value" }, md, vars: true));
            var msg = g.Message.Trim();
            if (msg.Length > 0)
            {
                // Client streaming: several messages separated by a line with ---
                var messages = msg.Split("\n---\n").Select(x => JsonFormat.Pretty(Fill(MaskJson(x)))).ToList();
                h.Append($"<h4>Message{(messages.Count > 1 ? $"s <span class=\"count\">{messages.Count}</span>" : "")}</h4>");
                foreach (var x in messages) h.Append(Code(x));
            }
            if (r.Examples is { Count: > 0 } exs)
            {
                h.Append($"<h4>Examples <span class=\"count\">{exs.Count}</span></h4>");
                foreach (var ex in exs) h.Append(Example(ex));
            }
            return h + "</article>";
        }

        string AuthPart(Auth a)
        {
            List<string[]> rows;
            switch (a.Type.ToString())
            {
                case "none": return "";
                case "bearer": rows = new() { new[] { "Header", "Authorization: Bearer " + (a.Token.Length == 0 ? "<token>" : a.Token) } }; break;
                case "basic": rows = new() { new[] { "Username", a.Username.Length == 0 ? "<username>" : a.Username }, new[] { "Password", a.Password.Length == 0 ? "<password>" : a.Password } }; break;
                case "apikey": rows = new() { new[] { "Key", a.ApiKey }, new[] { "Value", a.ApiValue.Length == 0 ? "<api-key>" : a.ApiValue }, new[] { "Sent in", a.ApiInHeader ? "Header" : "Query" } }; break;
                case "oauth2":
                    rows = new() { new[] { "Grant", Auth.Title(a.OAuthGrant) } };
                    if (a.OAuthAuthUrl.Length > 0 && a.OAuthGrant == OAuthGrant.authorizationCode) rows.Add(new[] { "Auth URL", a.OAuthAuthUrl });
                    if (a.OAuthTokenUrl.Length > 0) rows.Add(new[] { "Token URL", a.OAuthTokenUrl });
                    if (a.OAuthScope.Length > 0) rows.Add(new[] { "Scope", a.OAuthScope });
                    rows.Add(new[] { "Header", $"Authorization: {a.OAuthHeaderPrefix} <access token>" });
                    break;
                case "digest": rows = new() { new[] { "Username", a.Username.Length == 0 ? "<username>" : a.Username }, new[] { "Password", "<password>" } }; break;
                case "awsv4": rows = new() { new[] { "Region", a.AwsRegion }, new[] { "Service", a.AwsService }, new[] { "Keys", "<access-key> / <secret-key>" } }; break;
                default: rows = new() { new[] { "Credentials", "Not included" } }; break;   // newer kinds (JWT, NTLM…): their secrets stay out
            }
            return $"<h4>Authorization <span class=\"pill\">{E(AuthTitle(a))}</span></h4>" + Table(new[] { "", "" }, rows, vars: true, head: false);
        }

        static string LanguageTitle(RawLanguage l) => l switch
        {
            RawLanguage.json => "JSON", RawLanguage.javascript => "JavaScript", RawLanguage.html => "HTML", RawLanguage.xml => "XML", _ => "Text",
        };

        string BodyPart(Body b)
        {
            switch (b.Mode)
            {
                case BodyMode.none: return "";
                case BodyMode.raw:
                    var t = Fill(b.Raw);
                    if (t.Trim().Length == 0) return "";
                    return $"<h4>Body <span class=\"pill\">{E(LanguageTitle(b.Language))}</span></h4>" + Code(Pretty(t, b.Language));
                case BodyMode.graphql:
                    var h = "<h4>Body <span class=\"pill\">GraphQL</span></h4>" + Code(Fill(b.GraphqlQuery));
                    var v = Fill(b.GraphqlVariables).Trim();
                    if (v.Length > 0) h += "<div class=\"sub\">Variables</div>" + Code(JsonFormat.Pretty(v));
                    return h;
                case BodyMode.urlencoded:
                    var rows = b.Urlencoded.Where(x => x.Enabled && x.Key.Length > 0).ToList();
                    return rows.Count == 0 ? "" : "<h4>Body <span class=\"pill\">x-www-form-urlencoded</span></h4>" + Table(new[] { "Name", "Value" }, rows.Select(x => new[] { x.Key, x.Value }).ToList(), vars: true);
                case BodyMode.formdata:
                    var fr = b.Form.Where(x => x.Enabled && x.Key.Length > 0).ToList();
                    return fr.Count == 0 ? "" : "<h4>Body <span class=\"pill\">form-data</span></h4>"
                        + Table(new[] { "Name", "Value" }, fr.Select(x => new[] { x.Key, x.IsFile ? "file" : x.Value }).ToList(), vars: true);
                default:
                    return "<h4>Body <span class=\"pill\">binary</span></h4><p class=\"dim\">A file</p>";
            }
        }

        string Snippets(RequestSpec s)
        {
            var req = new CodeRequest(s, Fill);
            var tabs = new StringBuilder();
            var panes = new StringBuilder();
            for (int n = 0; n < options.Languages.Count; n++)
            {
                var l = options.Languages[n];
                var code = CodeGen.Code(req, l);
                tabs.Append($"<button class=\"tab{(n == 0 ? " on" : "")}\" data-i=\"{n}\">{E(TabTitle(l))}</button>");
                panes.Append($"<div class=\"pane\"{(n == 0 ? "" : " hidden")}>{Code(code)}</div>");
            }
            return $"<h4>Example request</h4><div class=\"tabs\"><div class=\"bar\">{tabs}</div>{panes}</div>";
        }

        string Example(ResponseExample ex)
        {
            var cls = ex.Status >= 500 ? "s5" : ex.Status >= 400 ? "s4" : ex.Status >= 300 ? "s3" : "s2";
            var h = new StringBuilder($"<details class=\"ex\"><summary><span class=\"st {cls}\">{ex.Status}</span><span class=\"n\">{E(ex.Name)}</span></summary><div class=\"exb\">");
            // What it was asked with
            var reqHeaders = ex.Request.Headers.Select(x => new[] { x.Name, IsSecretHeader(x.Name) ? Guarded(x.Value) : x.Value }).ToList();
            var rm = ex.Request.Method.ToUpperInvariant();
            h.Append($"<div class=\"sub\">Request</div><div class=\"url\"><code><b class=\"m m-{MethodClass(rm)}\">{E(rm)}</b> {WithVars(SafeUrl(ex.Request.Url))}</code></div>");
            if (reqHeaders.Count > 0) h.Append(Table(new[] { "Name", "Value" }, reqHeaders, vars: true));
            if (ex.Request.Body is { } rb && rb.Trim().Length > 0) h.Append(Code(Pretty(Fill(MaskJson(rb)), null)));
            // What came back
            h.Append("<div class=\"sub\">Response</div>");
            var resHeaders = ex.Headers.Select(x => new[] { x.Name, IsSecretHeader(x.Name) ? Hidden : x.Value }).ToList();
            if (resHeaders.Count > 0) h.Append(Table(new[] { "Name", "Value" }, resHeaders));
            if (ex.Binary)
                h.Append($"<p class=\"dim\">Binary body, {ex.BodyData.Length} bytes</p>");
            else if (ex.Body.Length > 0)
            {
                const int limit = 200_000;
                var text = ex.Body;
                var cut = ex.Truncated;
                var bytes = Encoding.UTF8.GetBytes(text);
                if (bytes.Length > limit) { text = Encoding.UTF8.GetString(bytes, 0, limit).TrimEnd('�'); cut = true; }
                h.Append(Code(Pretty(MaskJson(text), null)));
                if (cut) h.Append("<p class=\"dim\">The body is longer; only the start is shown.</p>");
            }
            return h + "</div></details>";
        }

        static string SafeUrl(string url)
        {
            var p = RawParams(url);
            if (!p.Any(x => LooksSecret(x.Key))) return url;
            foreach (var x in p) if (LooksSecret(x.Key)) x.Value = Guarded(x.Value);
            return WithRawParams(url, p);
        }

        // MARK: Pieces

        string Table(string[] cols, List<string[]> rows, bool vars = false, bool head = true)
        {
            var h = new StringBuilder("<table>");
            if (head) h.Append("<thead><tr>").Append(string.Concat(cols.Select(x => $"<th>{E(x)}</th>"))).Append("</tr></thead>");
            h.Append("<tbody>");
            foreach (var r in rows)
            {
                h.Append("<tr>");
                for (int n = 0; n < r.Length; n++)
                {
                    var content = n == 0 ? $"<code>{E(r[n])}</code>" : (vars ? WithVars(r[n]) : E(r[n]));
                    h.Append($"<td>{content}</td>");
                }
                h.Append("</tr>");
            }
            return h + "</tbody></table>";
        }

        static string Code(string text) => $"<div class=\"code\"><pre><code>{E(text)}</code></pre>{CopyButton(null)}</div>";

        /// `text` null: copies the code block it sits in.
        static string CopyButton(string? text)
        {
            var data = text == null ? "" : $" data-copy=\"{E(text)}\"";
            return $"<button class=\"copy\" title=\"Copy\"{data}><span>Copy</span></button>";
        }

        static string Pretty(string s, RawLanguage? language)
        {
            var t = s.Trim();
            if (language == RawLanguage.json || (language == null && (t.StartsWith('{') || t.StartsWith('[')))) return JsonFormat.Pretty(s);
            if (language == RawLanguage.xml || (language == null && t.StartsWith('<'))) return XmlFormat.Pretty(s) ?? s;
            return s;
        }

        static List<string> PathVariables(string url)
        {
            var path = url;
            var q = path.IndexOf('?');
            if (q >= 0) path = path[..q];
            var r = path.IndexOf("://", StringComparison.Ordinal);
            if (r >= 0) path = path[(r + 3)..];
            return path.Split('/', StringSplitOptions.RemoveEmptyEntries).Skip(1).Where(seg => seg.StartsWith(':') && seg.Length > 1).Select(seg => seg[1..]).ToList();
        }

        static string MethodClass(string m) => new[] { "GET", "POST", "PUT", "PATCH", "DELETE" }.Contains(m) ? m.ToLowerInvariant() : "other";

        static string Short(string m) => m switch { "DELETE" => "DEL", "OPTIONS" => "OPT", "PATCH" => "PATCH", _ => m.Length > 5 ? m[..5] : m };

        static string TabTitle(SnippetLanguage l) => l switch
        {
            SnippetLanguage.curl => "cURL", SnippetLanguage.javaHttpClient => "Java", SnippetLanguage.javaOkHttp => "OkHttp",
            SnippetLanguage.javaRestAssured => "RestAssured", SnippetLanguage.jsFetch => "JavaScript", SnippetLanguage.nodeAxios => "Node.js",
            SnippetLanguage.pythonRequests => "Python", SnippetLanguage.go => "Go", SnippetLanguage.csharp => "C#", SnippetLanguage.swift => "Swift", _ => "HTTP",
        };

        const string FolderIcon = "<svg class=\"fi\" viewBox=\"0 0 16 16\" aria-hidden=\"true\"><path d=\"M1.5 4.5a1 1 0 0 1 1-1h3.6l1.4 1.5h6a1 1 0 0 1 1 1v6.5a1 1 0 0 1-1 1h-11a1 1 0 0 1-1-1z\"/></svg>";
    }

    // MARK: Style and behaviour (the same as the Mac page)

    const string Css = """
    :root{--page:#FAFAFB;--surface:#FFFFFF;--alt:#F6F6F8;--side:#F4F4F6;--border:#E2E2E7;--strong:#CFCFD6;--text:#1B1C20;--text2:#62636C;--text3:#9A9BA3;
    --accent:#3E5BD8;--sel:#E3E7FB;--get:#1F8A5B;--post:#B86E00;--put:#2D63C8;--patch:#7A4FD0;--delete:#C4372C;--s2:#1F8A5B;--s3:#2D63C8;--s4:#B86E00;--s5:#C4372C;--grpc:#14807A;
    --mono:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;color-scheme:light dark}
    @media (prefers-color-scheme:dark){:root{--page:#1B1C1F;--surface:#212226;--alt:#26272C;--side:#16171A;--border:#2F3036;--strong:#3D3E46;--text:#E8E9EC;--text2:#9B9DA6;--text3:#6A6C75;
    --accent:#7B91F5;--sel:#262B44;--get:#4CC38A;--post:#F0B04B;--put:#6EA0F5;--patch:#A98BFA;--delete:#F07167;--s2:#4CC38A;--s3:#6EA0F5;--s4:#F0B04B;--s5:#F07167;--grpc:#4FC4BC}}
    *{box-sizing:border-box}html{scroll-behavior:smooth;scroll-padding-top:16px}
    body{margin:0;background:var(--page);color:var(--text);font:14px/1.55 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Helvetica,Arial,sans-serif;-webkit-font-smoothing:antialiased}
    a{color:var(--accent);text-decoration:none}a:hover{text-decoration:underline}
    code,pre{font-family:var(--mono);font-size:12.5px}
    #nav{position:fixed;inset:0 auto 0 0;width:290px;background:var(--side);border-right:1px solid var(--border);display:flex;flex-direction:column}
    .brand{display:flex;align-items:center;gap:10px;padding:18px 18px 12px;font-weight:650;font-size:15px}
    .logo{width:22px;height:22px;border-radius:6px;background:linear-gradient(135deg,#3E5BD8,#7B91F5);flex:none}
    .search{padding:0 14px 10px}#q{width:100%;padding:8px 11px;border:1px solid var(--border);border-radius:8px;background:var(--surface);color:var(--text);font:inherit;outline:none}
    #q:focus{border-color:var(--accent);box-shadow:0 0 0 3px color-mix(in srgb,var(--accent) 18%,transparent)}
    #tree{overflow:auto;flex:1;padding:0 8px 16px}#tree ul{list-style:none;margin:0;padding:0}#tree ul ul{padding-left:12px;border-left:1px solid var(--border);margin-left:9px}
    #tree a{display:flex;align-items:center;gap:8px;padding:4px 8px;border-radius:6px;color:var(--text);white-space:nowrap;overflow:hidden}
    #tree a:hover{background:color-mix(in srgb,var(--text) 6%,transparent);text-decoration:none}#tree a.on{background:var(--sel);color:var(--accent)}
    #tree .fold{font-weight:600;color:var(--text2);margin-top:6px}#tree .n{overflow:hidden;text-overflow:ellipsis}
    #nothing{color:var(--text3);padding:6px 18px}.foot{padding:10px 18px;border-top:1px solid var(--border);color:var(--text3);font-size:12px}
    .m{font:700 10.5px var(--mono);letter-spacing:.02em;min-width:40px;color:var(--text2)}.m-get{color:var(--get)}.m-post{color:var(--post)}.m-put{color:var(--put)}.m-patch{color:var(--patch)}.m-delete{color:var(--delete)}.m-grpc{color:var(--grpc)}
    main{margin-left:290px;padding:36px 48px 80px;max-width:1080px}
    .doc-head h1{font-size:30px;margin:0 0 6px;letter-spacing:-.01em}.meta{color:var(--text2);font-size:13px}.meta .dot{color:var(--text3);margin:0 4px}
    .note{color:var(--text3);font-size:12.5px;margin-top:18px}
    .md{margin-top:14px}.md p{margin:.6em 0}.md h1,.md h2,.md h3{margin:1.1em 0 .4em}.md code{background:var(--alt);padding:1px 5px;border-radius:4px}
    .md pre{background:var(--surface);border:1px solid var(--border);border-radius:8px;padding:12px;overflow:auto}.md pre code{background:none;padding:0}
    .md blockquote{margin:.6em 0;padding:2px 14px;border-left:3px solid var(--strong);color:var(--text2)}
    details.vars{margin-top:18px;background:var(--surface);border:1px solid var(--border);border-radius:10px;padding:10px 14px}details.vars summary{cursor:pointer;font-weight:600}
    .folder{margin-top:40px}.fh{display:flex;align-items:center;gap:9px;font-size:21px;margin:0 0 4px;padding-bottom:8px;border-bottom:1px solid var(--border)}
    .folder .folder .fh{font-size:17px;border:none}.fi{width:18px;height:18px;fill:none;stroke:var(--text2);stroke-width:1.3}
    .req{margin-top:22px;background:var(--surface);border:1px solid var(--border);border-radius:12px;padding:20px 22px;box-shadow:0 1px 2px rgba(0,0,0,.03)}
    .req h3{display:flex;align-items:center;gap:10px;margin:0 0 10px;font-size:17px}
    .url{position:relative;display:flex;align-items:center;gap:8px;background:var(--alt);border:1px solid var(--border);border-radius:8px;padding:8px 10px;overflow:auto}
    .url code{flex:1;white-space:pre-wrap;word-break:break-all}.var{color:var(--accent);font-weight:600}
    h4{margin:20px 0 8px;font-size:12px;text-transform:uppercase;letter-spacing:.05em;color:var(--text2);display:flex;align-items:center;gap:8px}
    .pill{text-transform:none;letter-spacing:0;font-weight:600;font-size:11px;padding:1px 8px;border-radius:999px;background:var(--alt);border:1px solid var(--border);color:var(--text2)}
    .count{font-size:11px;color:var(--text3)}.sub{font-size:12px;font-weight:600;color:var(--text2);margin:12px 0 6px}
    table{border-collapse:collapse;width:100%;font-size:13px;margin:4px 0}th{text-align:left;font-weight:600;color:var(--text2);background:var(--alt)}
    th,td{border:1px solid var(--border);padding:6px 10px;vertical-align:top}td code{font-size:12.5px}td{word-break:break-word}.dim{color:var(--text3)}
    .secret{font-size:11px;font-weight:600;color:var(--s4);border:1px solid color-mix(in srgb,var(--s4) 40%,transparent);padding:0 6px;border-radius:999px}
    .code{position:relative}.code pre{margin:0;background:var(--alt);border:1px solid var(--border);border-radius:8px;padding:12px 14px;overflow:auto;max-height:460px;line-height:1.5}
    .copy{position:absolute;top:7px;right:7px;font:600 11px -apple-system,sans-serif;color:var(--text2);background:var(--surface);border:1px solid var(--border);border-radius:6px;padding:3px 9px;cursor:pointer;opacity:.0;transition:opacity .15s}
    .url .copy{position:static;opacity:1}.code:hover .copy,.copy:focus{opacity:1}.copy.done{color:var(--s2);border-color:var(--s2)}
    .tabs .bar{display:flex;gap:2px;border-bottom:1px solid var(--border);margin-bottom:8px}
    .tab{font:inherit;font-size:12.5px;background:none;border:none;border-bottom:2px solid transparent;padding:6px 10px;color:var(--text2);cursor:pointer;margin-bottom:-1px}
    .tab.on{color:var(--text);border-bottom-color:var(--accent);font-weight:600}
    details.ex{border:1px solid var(--border);border-radius:9px;margin:8px 0;background:var(--surface)}details.ex summary{cursor:pointer;display:flex;align-items:center;gap:10px;padding:8px 12px;font-weight:550}
    .exb{padding:0 12px 12px}.st{font:700 11.5px var(--mono);padding:1px 7px;border-radius:5px;color:#fff}.s2{background:var(--s2)}.s3{background:var(--s3)}.s4{background:var(--s4)}.s5{background:var(--s5)}
    @media (prefers-color-scheme:dark){.st{color:#141518}}
    .hide{display:none!important}
    @media (max-width:860px){#nav{position:static;width:auto;height:auto;max-height:50vh}main{margin:0;padding:22px}}
    @media print{#nav,.copy,.tabs .bar{display:none!important}main{margin:0;padding:0;max-width:none}body{background:#fff;color:#000;font-size:11pt}
    .req{break-inside:avoid-page;box-shadow:none;border-color:#ccc}.pane[hidden]{display:none}.code pre{max-height:none;white-space:pre-wrap;word-break:break-all}
    .folder{break-before:page}.folder:first-of-type{break-before:auto}@page{size:A4;margin:16mm 14mm}}
    """;

    const string Js = """
    (function(){
    var q=document.getElementById('q'),none=document.getElementById('nothing');
    var arts=[].slice.call(document.querySelectorAll('article.req')),items=[].slice.call(document.querySelectorAll('#tree li.nr'));
    function filter(){var t=q.value.trim().toLowerCase(),shown=0;
     items.forEach(function(li){var ok=!t||li.getAttribute('data-s').indexOf(t)>=0;li.classList.toggle('hide',!ok);if(ok)shown++;});
     [].slice.call(document.querySelectorAll('#tree li.nf')).reverse().forEach(function(f){f.classList.toggle('hide',!!t&&!f.querySelector('li.nr:not(.hide)'));});
     arts.forEach(function(a){a.classList.toggle('hide',!!t&&a.getAttribute('data-s').indexOf(t)<0);});
     [].slice.call(document.querySelectorAll('section.folder')).reverse().forEach(function(s){s.classList.toggle('hide',!!t&&!s.querySelector('article.req:not(.hide)'));});
     none.hidden=shown>0||!t;}
    q.addEventListener('input',filter);
    document.addEventListener('keydown',function(e){if((e.metaKey||e.ctrlKey)&&e.key==='k'){e.preventDefault();q.focus();q.select();}});
    function copy(text,btn){function ok(){btn.classList.add('done');btn.firstChild.textContent='Copied';setTimeout(function(){btn.classList.remove('done');btn.firstChild.textContent='Copy';},1300);}
     if(navigator.clipboard&&window.isSecureContext){navigator.clipboard.writeText(text).then(ok,fallback);}else fallback();
     function fallback(){var a=document.createElement('textarea');a.value=text;a.style.position='fixed';a.style.opacity='0';document.body.appendChild(a);a.select();try{document.execCommand('copy');ok();}catch(e){}document.body.removeChild(a);}}
    document.addEventListener('click',function(e){var b=e.target.closest('.copy');if(b){var t=b.hasAttribute('data-copy')?b.getAttribute('data-copy'):b.parentNode.querySelector('code').textContent;copy(t,b);return;}
     var tab=e.target.closest('.tab');if(tab){var box=tab.closest('.tabs'),i=+tab.getAttribute('data-i');
      [].forEach.call(box.querySelectorAll('.tab'),function(x,n){x.classList.toggle('on',n===i);});[].forEach.call(box.querySelectorAll('.pane'),function(p,n){p.hidden=n!==i;});
      try{localStorage.setItem('postix-docs-lang',i);}catch(_){}}});
    try{var saved=localStorage.getItem('postix-docs-lang');if(saved!==null)[].forEach.call(document.querySelectorAll('.tabs'),function(box){var b=box.querySelectorAll('.tab')[+saved];if(b)b.click();});}catch(_){}
    var links={};[].forEach.call(document.querySelectorAll('#tree a'),function(a){links[a.getAttribute('href').slice(1)]=a;});
    if('IntersectionObserver' in window){var cur=null;var io=new IntersectionObserver(function(es){es.forEach(function(en){if(en.isIntersecting){var a=links[en.target.id];if(a){if(cur)cur.classList.remove('on');a.classList.add('on');cur=a;}}});},{rootMargin:'0px 0px -70% 0px'});
     arts.forEach(function(a){io.observe(a);});}
    window.addEventListener('beforeprint',function(){[].forEach.call(document.querySelectorAll('details'),function(d){d.open=true;});});
    })();
    """;
}
