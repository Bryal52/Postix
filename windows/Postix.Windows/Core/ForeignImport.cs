using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Postix.Core;

/// Collections from other tools: OpenAPI 3 and Swagger 2 (JSON or YAML), Insomnia (v4 JSON, v5 YAML) and HAR.
public static class ForeignImport
{
    public sealed class Result
    {
        public required RequestCollection Collection { get; init; }
        public List<RequestEnvironment> Environments { get; init; } = new();
        public required string Format { get; init; }
    }

    public sealed class ImportException(string m) : Exception(m);

    /// The file as JSON, or YAML when it isn't JSON.
    public static JsonNode? Document(string text)
    {
        try { return JsonNode.Parse(text); } catch { }
        if (text.Length == 0) return null;
        var head = text[..Math.Min(4000, text.Length)];
        if (!head.Contains("openapi:") && !head.Contains("swagger:") && !head.Contains("insomnia") && !head.Contains("paths:")) return null;
        try { return Yaml.Parse(text); } catch { return null; }
    }

    /// null when it isn't one of these formats; throws when it is but holds nothing usable.
    public static Result? Import(string text)
    {
        if (Document(text) is not JsonObject o) return null;
        Result r;
        var sw = o["swagger"];
        if (o["openapi"] != null || Str(sw).StartsWith('2')) r = new OpenApiImport(o).Run();
        else if (Str(o["_type"]) == "export" && o["resources"] is JsonArray) r = Insomnia4(o);
        else if (Str(o["type"]).StartsWith("collection.insomnia.rest")) r = Insomnia5(o);
        else if (o["log"] is JsonObject log && log["entries"] is JsonArray) r = Har(log);
        else return null;
        if (!r.Collection.AllNodes().Any(n => !n.IsFolder)) throw new ImportException(r.Format + ": no requests in the file");
        return r;
    }

    // ---------- helpers

    public static string Str(JsonNode? v)
    {
        if (v is not JsonValue jv) return "";
        if (jv.TryGetValue<string>(out var str)) return str;
        if (jv.TryGetValue<bool>(out var b)) return b ? "true" : "false";
        if (jv.TryGetValue<long>(out var l)) return l.ToString(CultureInfo.InvariantCulture);
        if (jv.TryGetValue<int>(out var n)) return n.ToString(CultureInfo.InvariantCulture);
        double d;
        if (jv.TryGetValue<double>(out var dd)) d = dd;
        else if (jv.TryGetValue<JsonElement>(out var e))
        {
            switch (e.ValueKind)
            {
                case JsonValueKind.String: return e.GetString()!;
                case JsonValueKind.True: return "true";
                case JsonValueKind.False: return "false";
                case JsonValueKind.Number:
                    if (e.TryGetInt64(out var el)) return el.ToString(CultureInfo.InvariantCulture);
                    d = e.GetDouble(); break;
                default: return "";
            }
        }
        else return jv.ToJsonString().Trim('"');
        return d == Math.Round(d) && Math.Abs(d) < 1e15 ? ((long)d).ToString(CultureInfo.InvariantCulture) : d.ToString(CultureInfo.InvariantCulture);
    }
    static bool Bool(JsonNode? v) => Str(v) == "true";
    static double Num(JsonNode? v) => double.TryParse(Str(v), NumberStyles.Float, CultureInfo.InvariantCulture, out var d) ? d : 0;
    public static List<JsonObject> List(JsonNode? v) => v is JsonArray a ? a.OfType<JsonObject>().ToList() : new();

    /// Insomnia's {{ _.name }} and {{name}} → {{name}}.
    static string IVars(string s) => Regex.Replace(Regex.Replace(s, "\\{\\{\\s*_\\.([A-Za-z0-9_.\\-]+)\\s*\\}\\}", "{{$1}}"), "\\{\\{\\s*([A-Za-z0-9_.\\-]+)\\s*\\}\\}", "{{$1}}");

    public static string AppendQuery(string url, List<(string, string)> pairs) =>
        pairs.Count == 0 ? url : url + (url.Contains('?') ? "&" : "?") + string.Join("&", pairs.Select(p => p.Item2.Length == 0 ? p.Item1 : $"{p.Item1}={p.Item2}"));

    static RawLanguage Language(string mime, string text)
    {
        var m = mime.ToLowerInvariant();
        if (m.Contains("json")) return RawLanguage.json;
        if (m.Contains("xml")) return RawLanguage.xml;
        if (m.Contains("html")) return RawLanguage.html;
        if (m.Contains("javascript")) return RawLanguage.javascript;
        var t = text.TrimStart();
        if (m.Length == 0 && (t.StartsWith('{') || t.StartsWith('['))) return RawLanguage.json;
        if (m.Length == 0 && t.StartsWith('<')) return RawLanguage.xml;
        return RawLanguage.text;
    }

    static List<EnvVariable> FlatEnv(JsonNode? data, string prefix = "")
    {
        if (data is not JsonObject d) return new();
        return d.OrderBy(kv => kv.Key, StringComparer.Ordinal).SelectMany(kv => kv.Value is JsonObject nested
            ? FlatEnv(nested, prefix + kv.Key + ".") : [new EnvVariable(prefix + kv.Key, IVars(Str(kv.Value)))]).ToList();
    }

    static string PrettyJson(JsonNode? v) => v == null ? "" : v.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });

    // ---------- Insomnia v4 (JSON export)

    static Auth InsomniaAuth(JsonNode? n)
    {
        var r = new Auth();
        if (n is not JsonObject a || Bool(a["disabled"])) return r;
        string S(string k) => IVars(Str(a[k]));
        switch (Str(a["type"]))
        {
            case "bearer": r.Type = AuthType.bearer; r.Token = S("token"); break;
            case "basic": r.Type = AuthType.basic; r.Username = S("username"); r.Password = S("password"); break;
            case "digest": r.Type = AuthType.digest; r.Username = S("username"); r.Password = S("password"); break;
            case "apikey": r.Type = AuthType.apikey; r.ApiKey = S("key"); r.ApiValue = S("value"); r.ApiInHeader = Str(a["addTo"]) != "queryParams"; break;
            case "iam":
                r.Type = AuthType.awsv4; r.AwsAccessKey = S("accessKeyId"); r.AwsSecretKey = S("secretAccessKey"); r.AwsSessionToken = S("sessionToken");
                if (S("region").Length > 0) r.AwsRegion = S("region");
                if (S("service").Length > 0) r.AwsService = S("service");
                break;
            case "oauth2":
                r.Type = AuthType.oauth2;
                r.OAuthGrant = Str(a["grantType"]) switch { "client_credentials" => OAuthGrant.clientCredentials, "password" => OAuthGrant.password, _ => OAuthGrant.authorizationCode };
                r.OAuthAuthUrl = S("authorizationUrl"); r.OAuthTokenUrl = S("accessTokenUrl"); r.OAuthClientId = S("clientId");
                r.OAuthClientSecret = S("clientSecret"); r.OAuthScope = S("scope"); r.Username = S("username"); r.Password = S("password");
                if (S("redirectUrl").Length > 0) r.OAuthCallbackUrl = S("redirectUrl");
                r.OAuthPkce = a["usePkce"] == null || Bool(a["usePkce"]);
                r.OAuthClientAuthHeader = Str(a["credentialsInBody"]) != "true";
                break;
        }
        return r;
    }

    static Node InsomniaRequest(JsonObject o)
    {
        var s = new RequestSpec { Method = Str(o["method"]).Length == 0 ? "GET" : Str(o["method"]).ToUpperInvariant() };
        var ps = List(o["parameters"]).Where(p => !Bool(p["disabled"])).Select(p => (IVars(Str(p["name"])), IVars(Str(p["value"])))).ToList();
        s.Url = AppendQuery(IVars(Str(o["url"])), ps);
        s.Headers = List(o["headers"]).Where(h => Str(h["name"]).Length > 0).Select(h => new KV(IVars(Str(h["name"])), IVars(Str(h["value"])), !Bool(h["disabled"]))).ToList();
        s.Auth = InsomniaAuth(o["authentication"]);
        if (o["body"] is JsonObject b)
        {
            var mime = Str(b["mimeType"]).ToLowerInvariant();
            var fields = List(b["params"]);
            if (mime.Contains("x-www-form-urlencoded"))
            {
                s.Body.Mode = BodyMode.urlencoded;
                s.Body.Urlencoded = fields.Select(f => new KV(IVars(Str(f["name"])), IVars(Str(f["value"])), !Bool(f["disabled"]))).ToList();
            }
            else if (mime.Contains("multipart/form-data"))
            {
                s.Body.Mode = BodyMode.formdata;
                s.Body.Form = fields.Select(f =>
                {
                    var isFile = Str(f["type"]) == "file";
                    return new KV(IVars(Str(f["name"])), isFile ? Str(f["fileName"]) : IVars(Str(f["value"])), !Bool(f["disabled"]), isFile);
                }).ToList();
            }
            else if (mime.Contains("graphql"))
            {
                s.Body.Mode = BodyMode.graphql;
                try
                {
                    if (JsonNode.Parse(Str(b["text"])) is JsonObject j)
                    {
                        s.Body.GraphqlQuery = Str(j["query"]);
                        if (j["variables"] is { } v) s.Body.GraphqlVariables = PrettyJson(v);
                    }
                }
                catch { }
            }
            else if (Str(b["text"]).Length > 0)
            {
                s.Body.Mode = BodyMode.raw;
                s.Body.Raw = IVars(Str(b["text"]));
                s.Body.Language = Language(mime, s.Body.Raw);
                s.Headers.RemoveAll(h => h.Key.Equals("Content-Type", StringComparison.OrdinalIgnoreCase) && h.Value.ToLowerInvariant() == mime && mime.Contains("json"));
            }
            else if (mime == "application/octet-stream" && Str(b["fileName"]).Length > 0) { s.Body.Mode = BodyMode.binary; s.Body.BinaryPath = Str(b["fileName"]); }
        }
        return Node.Request(Str(o["name"]).Length == 0 ? $"{s.Method} {s.Url}" : Str(o["name"]), s);
    }

    static Result Insomnia4(JsonObject o)
    {
        var res = List(o["resources"]);
        var workspace = res.FirstOrDefault(r => Str(r["_type"]) == "workspace");
        var rootId = Str(workspace?["_id"]);
        var children = res.GroupBy(r => Str(r["parentId"])).ToDictionary(g => g.Key, g => g.ToList());
        List<Node> Items(string parent, int depth = 0)
        {
            if (depth >= 40 || !children.TryGetValue(parent, out var kids)) return new();
            return kids.OrderBy(r => Num(r["metaSortKey"])).Select(r => Str(r["_type"]) switch
            {
                "request" => InsomniaRequest(r),
                "request_group" => Node.Folder(Str(r["name"]), Items(Str(r["_id"]), depth + 1)),
                _ => null,
            }).OfType<Node>().ToList();
        }
        var top = Items(rootId);
        if (rootId.Length == 0 || top.Count == 0)
        {
            var ids = res.Select(r => Str(r["_id"])).ToHashSet();
            top = res.Where(r => Str(r["_type"]) is "request" or "request_group" && !ids.Contains(Str(r["parentId"])))
                .OrderBy(r => Num(r["metaSortKey"]))
                .Select(r => Str(r["_type"]) == "request" ? InsomniaRequest(r) : Node.Folder(Str(r["name"]), Items(Str(r["_id"])))).ToList();
        }
        var c = new RequestCollection { Name = Str(workspace?["name"]).Length == 0 ? "Insomnia" : Str(workspace?["name"]), Items = top };
        var envs = res.Where(r => Str(r["_type"]) == "environment").ToList();
        var envIds = envs.Select(e => Str(e["_id"])).ToHashSet();
        var bas = envs.FirstOrDefault(e => Str(e["parentId"]) == rootId || (!envIds.Contains(Str(e["parentId"])) && Str(e["parentId"]).StartsWith("wrk")));
        if (bas != null) c.Variables = FlatEnv(bas["data"]).Select(v => new KV(v.Key, v.Value)).ToList();
        var subs = bas == null ? new() : envs.Where(e => Str(e["parentId"]) == Str(bas["_id"])).Select(e => new RequestEnvironment { Name = Str(e["name"]), Values = FlatEnv(e["data"]) }).ToList();
        return new Result { Collection = c, Environments = subs, Format = "Insomnia" };
    }

    // ---------- Insomnia v5 (YAML)

    static Result Insomnia5(JsonObject o)
    {
        List<Node> Items(List<JsonObject> list, int depth = 0)
        {
            if (depth >= 40) return new();
            return list.Select(r =>
            {
                if (r["children"] is JsonArray kids) return Node.Folder(Str(r["name"]), Items(kids.OfType<JsonObject>().ToList(), depth + 1));
                return r["url"] != null || r["method"] != null ? InsomniaRequest(r) : null;
            }).OfType<Node>().ToList();
        }
        var c = new RequestCollection { Name = Str(o["name"]).Length == 0 ? "Insomnia" : Str(o["name"]), Items = Items(List(o["collection"])) };
        var envs = new List<RequestEnvironment>();
        if (o["environments"] is JsonObject e)
        {
            c.Variables = FlatEnv(e["data"]).Select(v => new KV(v.Key, v.Value)).ToList();
            envs = List(e["subEnvironments"]).Select(x => new RequestEnvironment { Name = Str(x["name"]), Values = FlatEnv(x["data"]) }).ToList();
        }
        return new Result { Collection = c, Environments = envs, Format = "Insomnia" };
    }

    // ---------- HAR

    static Result Har(JsonObject log)
    {
        var skip = new HashSet<string> { "content-length", "accept-encoding", "host", "connection" };
        var nodes = new List<Node>();
        foreach (var e in List(log["entries"]))
        {
            if (e["request"] is not JsonObject r || Str(r["url"]).Length == 0) continue;
            var s = new RequestSpec { Method = Str(r["method"]).Length == 0 ? "GET" : Str(r["method"]).ToUpperInvariant(), Url = Str(r["url"]) };
            s.Headers = List(r["headers"]).Where(h => !Str(h["name"]).StartsWith(':') && !skip.Contains(Str(h["name"]).ToLowerInvariant()))
                .Select(h => new KV(Str(h["name"]), Str(h["value"]))).ToList();
            if (r["postData"] is JsonObject p)
            {
                var mime = Str(p["mimeType"]).ToLowerInvariant();
                var ps = List(p["params"]);
                if (mime.Contains("multipart/form-data") && ps.Count > 0)
                {
                    s.Body.Mode = BodyMode.formdata;
                    s.Body.Form = ps.Select(x => new KV(Str(x["name"]), x["fileName"] != null ? Str(x["fileName"]) : Str(x["value"]), true, x["fileName"] != null)).ToList();
                    s.Headers.RemoveAll(h => h.Key.Equals("Content-Type", StringComparison.OrdinalIgnoreCase));
                }
                else if (mime.Contains("x-www-form-urlencoded"))
                {
                    s.Body.Mode = BodyMode.urlencoded;
                    s.Body.Urlencoded = ps.Count > 0 ? ps.Select(x => new KV(Str(x["name"]), Str(x["value"]))).ToList()
                        : Str(p["text"]).Split('&', StringSplitOptions.RemoveEmptyEntries).Select(kv => kv.Split('=', 2))
                            .Select(kv => new KV(Uri.UnescapeDataString(kv[0].Replace('+', ' ')), kv.Length > 1 ? Uri.UnescapeDataString(kv[1].Replace('+', ' ')) : "")).ToList();
                }
                else if (Str(p["text"]).Length > 0) { s.Body.Mode = BodyMode.raw; s.Body.Raw = Str(p["text"]); s.Body.Language = Language(mime, s.Body.Raw); }
            }
            var path = Uri.TryCreate(s.Url, UriKind.Absolute, out var u) ? u.AbsolutePath : s.Url;
            nodes.Add(Node.Request($"{s.Method} {(path.Length == 0 ? "/" : path)}", s));
        }
        var title = Str(List(log["pages"]).FirstOrDefault()?["title"]);
        return new Result { Collection = new RequestCollection { Name = title.Length == 0 ? "HAR import" : title, Items = nodes }, Format = "HAR" };
    }
}

/// OpenAPI 3 / Swagger 2 → a collection: tags become folders, {{baseUrl}} and path parameters become collection variables.
sealed class OpenApiImport(JsonObject root)
{
    readonly bool swagger2 = root["swagger"] != null && root["openapi"] == null;
    readonly Dictionary<string, string> variables = new();
    readonly List<string> variableOrder = new();
    static readonly string[] Methods = ["get", "post", "put", "patch", "delete", "head", "options"];
    static string S(JsonNode? n) => ForeignImport.Str(n);

    void AddVar(string name, string value)
    {
        if (!variables.TryGetValue(name, out var old)) { variableOrder.Add(name); variables[name] = value; }
        else if (old.Length == 0 && value.Length > 0) variables[name] = value;
    }

    /// Follows "$ref": "#/…" inside the file.
    JsonObject? Deref(JsonNode? v)
    {
        if (v is not JsonObject o) return null;
        for (int d = 0; d < 12 && o["$ref"] is JsonValue rv && S(rv) is { } r; d++)
        {
            if (!r.StartsWith("#/")) return new JsonObject();
            JsonNode? cur = root;
            foreach (var part in r[2..].Split('/')) cur = (cur as JsonObject)?[part.Replace("~1", "/").Replace("~0", "~")];
            if (cur is not JsonObject next) return new JsonObject();
            o = next;
        }
        return o;
    }

    int sampleBudget;

    /// A sample value for a schema: its example, default or enum, else made from its type.
    JsonNode? Sample(JsonNode? schema, int depth = 0)
    {
        // Each sample may visit 20 000 schema nodes at most: $refs that fan out ("billion laughs") would make millions.
        if (depth == 0) sampleBudget = 20_000;
        if (--sampleBudget <= 0 || depth >= 8 || Deref(schema) is not { } s) return null;
        if (s.ContainsKey("example")) return s["example"]?.DeepClone();
        if (s.ContainsKey("default")) return s["default"]?.DeepClone();
        if (s["enum"] is JsonArray en && en.Count > 0) return en[0]?.DeepClone();
        if (s["allOf"] is JsonArray all)
        {
            var merged = new JsonObject();
            foreach (var part in all) if (Sample(part, depth + 1) is JsonObject po) foreach (var kv in po) if (!merged.ContainsKey(kv.Key)) merged[kv.Key] = kv.Value?.DeepClone();
            return merged;
        }
        if ((s["oneOf"] ?? s["anyOf"]) is JsonArray one && one.Count > 0) return Sample(one[0], depth + 1);
        var type = s["type"] is JsonArray ts ? ts.Select(S).FirstOrDefault(t => t != "null") ?? "" : S(s["type"]);
        if (type.Length == 0) type = s["properties"] != null ? "object" : s["items"] != null ? "array" : "string";
        switch (type)
        {
            case "object":
                var o = new JsonObject();
                if (s["properties"] is JsonObject props) foreach (var kv in props) o[kv.Key] = Sample(kv.Value, depth + 1);
                return o;
            case "array": return new JsonArray(Sample(s["items"], depth + 1));
            case "integer": case "number": return JsonValue.Create(0);
            case "boolean": return JsonValue.Create(true);
            default:
                return JsonValue.Create(S(s["format"]) switch
                {
                    "date-time" => "2024-01-01T00:00:00Z", "date" => "2024-01-01", "email" => "user@example.com",
                    "uuid" => "3fa85f64-5717-4562-b3fc-2c963f66afa6", "uri" or "url" => "https://example.com", "binary" => "", _ => "string",
                });
        }
    }

    static string JsonText(JsonNode? v)
    {
        if (v is JsonValue jv && jv.GetValueKind() == JsonValueKind.String) return S(v);
        if (v == null) return "null";
        if (v is JsonObject or JsonArray)
        {
            var sorted = Sort(v);
            return sorted!.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
        }
        return S(v);
    }
    static JsonNode? Sort(JsonNode? n) => n switch
    {
        JsonObject o => new JsonObject(o.OrderBy(kv => kv.Key, StringComparer.Ordinal).Select(kv => KeyValuePair.Create(kv.Key, Sort(kv.Value)))),
        JsonArray a => new JsonArray(a.Select(Sort).ToArray()),
        _ => n?.DeepClone(),
    };

    string BaseUrl()
    {
        if (swagger2)
        {
            var host = S(root["host"]);
            var scheme = root["schemes"] is JsonArray sc && sc.Count > 0 ? S(sc[0]) : "https";
            var b = S(root["basePath"]);
            return host.Length == 0 ? b : $"{scheme}://{host}{(b == "/" ? "" : b)}";
        }
        var server = ForeignImport.List(root["servers"]).FirstOrDefault();
        if (server == null) return "";
        var url = S(server["url"]);
        if (server["variables"] is JsonObject vars) foreach (var kv in vars) url = url.Replace("{" + kv.Key + "}", S((kv.Value as JsonObject)?["default"]));
        return url.EndsWith('/') ? url[..^1] : url;
    }

    void UserPass(Auth a) { a.Username = "{{username}}"; a.Password = "{{password}}"; AddVar("username", ""); AddVar("password", ""); }

    Auth AuthFor(JsonObject op)
    {
        var a = new Auth();
        var reqs = ForeignImport.List(op["security"] ?? root["security"]);
        var name = reqs.FirstOrDefault()?.Select(kv => kv.Key).OrderBy(k => k, StringComparer.Ordinal).FirstOrDefault();
        if (name == null) return a;
        var schemes = swagger2 ? root["securityDefinitions"] as JsonObject : (root["components"] as JsonObject)?["securitySchemes"] as JsonObject;
        if (Deref(schemes?[name]) is not { } s) return a;
        var scopes = string.Join(" ", (reqs[0][name] as JsonArray ?? new()).Select(S));
        switch (S(s["type"]).ToLowerInvariant())
        {
            case "http":
                var scheme = S(s["scheme"]).ToLowerInvariant();
                if (scheme == "basic") { a.Type = AuthType.basic; UserPass(a); }
                else if (scheme == "digest") { a.Type = AuthType.digest; UserPass(a); }
                else { a.Type = AuthType.bearer; a.Token = "{{bearerToken}}"; AddVar("bearerToken", ""); }
                break;
            case "basic": a.Type = AuthType.basic; UserPass(a); break;
            case "apikey":
                a.Type = AuthType.apikey; a.ApiKey = S(s["name"]); a.ApiValue = "{{apiKey}}"; a.ApiInHeader = S(s["in"]) != "query"; AddVar("apiKey", ""); break;
            case "oauth2":
                a.Type = AuthType.oauth2;
                a.OAuthClientId = "{{clientId}}"; a.OAuthClientSecret = "{{clientSecret}}"; AddVar("clientId", ""); AddVar("clientSecret", "");
                if (swagger2)
                {
                    a.OAuthAuthUrl = S(s["authorizationUrl"]); a.OAuthTokenUrl = S(s["tokenUrl"]);
                    a.OAuthGrant = S(s["flow"]) switch { "application" => OAuthGrant.clientCredentials, "password" => OAuthGrant.password, _ => OAuthGrant.authorizationCode };
                }
                else
                {
                    var flows = s["flows"] as JsonObject ?? new();
                    if (flows["authorizationCode"] is JsonObject f1) { a.OAuthGrant = OAuthGrant.authorizationCode; a.OAuthAuthUrl = S(f1["authorizationUrl"]); a.OAuthTokenUrl = S(f1["tokenUrl"]); }
                    else if (flows["clientCredentials"] is JsonObject f2) { a.OAuthGrant = OAuthGrant.clientCredentials; a.OAuthTokenUrl = S(f2["tokenUrl"]); }
                    else if (flows["password"] is JsonObject f3) { a.OAuthGrant = OAuthGrant.password; a.OAuthTokenUrl = S(f3["tokenUrl"]); }
                }
                a.OAuthScope = scopes;
                if (a.OAuthGrant == OAuthGrant.password) UserPass(a);
                break;
        }
        return a;
    }

    Node Request(string path, string method, JsonObject op, JsonArray? shared)
    {
        var s = new RequestSpec { Method = method.ToUpperInvariant() };
        var urlPath = Regex.Replace(path, "\\{([^}/]+)\\}", "{{$1}}");
        var ps = new Dictionary<string, JsonObject>(); var order = new List<string>();
        foreach (var raw in (shared ?? new()).Concat(op["parameters"] as JsonArray ?? new()))
        {
            if (Deref(raw) is not { } p) continue;
            var key = S(p["in"]) + ":" + S(p["name"]);
            if (!ps.ContainsKey(key)) order.Add(key);
            ps[key] = p;
        }
        var query = new List<(string, string)>(); var form = new List<KV>(); var multipart = false;
        foreach (var key in order)
        {
            var p = ps[key];
            var name = S(p["name"]);
            var required = S(p["required"]) == "true";
            // A real value only: the parameter's own example, then its schema's example, default or first enum value.
            // Type placeholders ("string", 0) are not values, so those stay empty, like Postman leaves them for you to fill.
            var schema = Deref(p["schema"]);
            JsonNode? example = p["example"]
                ?? (p["examples"] as JsonObject)?.Select(kv => (kv.Value as JsonObject)?["value"]).FirstOrDefault()
                ?? schema?["example"] ?? schema?["default"] ?? (schema?["enum"] as JsonArray)?.FirstOrDefault()
                ?? (swagger2 ? p["default"] ?? (p["enum"] as JsonArray)?.FirstOrDefault() : null);
            var hasExample = p.ContainsKey("example") || example != null;
            var value = example is JsonValue ? S(example) : "";
            switch (S(p["in"]))
            {
                case "path": AddVar(name, value); break;
                case "query": if (required || hasExample) query.Add((name, value)); break;
                case "header":
                    if (name.ToLowerInvariant() is not ("accept" or "content-type" or "authorization")) s.Headers.Add(new KV(name, value, required)); break;
                case "formData":
                    var isFile = S(p["type"]) == "file";
                    multipart |= isFile;
                    form.Add(new KV(name, isFile ? "" : value, true, isFile)); break;
                case "body":
                    s.Body.Mode = BodyMode.raw; s.Body.Language = RawLanguage.json; s.Body.Raw = JsonText(Sample(p["schema"])); break;
            }
        }
        // "name=" even when empty: a required parameter shows up as a slot to fill in.
        s.Url = "{{baseUrl}}" + urlPath + (query.Count == 0 ? "" : "?" + string.Join("&", query.Select(q => $"{q.Item1}={q.Item2}")));
        if (form.Count > 0)
        {
            var consumes = ((op["consumes"] ?? root["consumes"]) as JsonArray ?? new()).Select(S).ToList();
            if (multipart || consumes.Contains("multipart/form-data")) { s.Body.Mode = BodyMode.formdata; s.Body.Form = form; }
            else { s.Body.Mode = BodyMode.urlencoded; s.Body.Urlencoded = form; }
        }
        if (Deref(op["requestBody"]) is { } rb && rb["content"] is JsonObject content)
        {
            var types = content.Select(kv => kv.Key).OrderBy(k => k, StringComparer.Ordinal).ToList();
            var pick = types.FirstOrDefault(t => t.Contains("json")) ?? types.FirstOrDefault(t => t.Contains("x-www-form-urlencoded"))
                ?? types.FirstOrDefault(t => t.Contains("multipart")) ?? types.FirstOrDefault(t => t.Contains("xml")) ?? types.FirstOrDefault();
            if (pick != null && content[pick] is JsonObject media)
            {
                var example = media["example"] ?? (media["examples"] as JsonObject is { } ex ? ex.OrderBy(kv => kv.Key, StringComparer.Ordinal).Select(kv => Deref(kv.Value)?["value"]).FirstOrDefault() : null);
                var value = example ?? Sample(media["schema"]);
                if (pick.Contains("x-www-form-urlencoded") || pick.Contains("multipart"))
                {
                    var props = Deref(media["schema"])?["properties"] as JsonObject ?? new();
                    var rows = props.OrderBy(kv => kv.Key, StringComparer.Ordinal).Select(kv =>
                    {
                        var isFile = S(Deref(kv.Value)?["format"]) == "binary";
                        var v = (value as JsonObject)?[kv.Key] ?? Sample(kv.Value);
                        return new KV(kv.Key, isFile ? "" : S(v), true, isFile && pick.Contains("multipart"));
                    }).ToList();
                    if (pick.Contains("multipart")) { s.Body.Mode = BodyMode.formdata; s.Body.Form = rows; } else { s.Body.Mode = BodyMode.urlencoded; s.Body.Urlencoded = rows; }
                }
                else
                {
                    s.Body.Mode = BodyMode.raw;
                    s.Body.Raw = JsonText(value);
                    s.Body.Language = pick.Contains("json") ? RawLanguage.json : pick.Contains("xml") ? RawLanguage.xml : pick.Contains("html") ? RawLanguage.html : RawLanguage.text;
                    if (!pick.Contains("json") && !pick.Contains("xml") && !pick.Contains("text/plain")) s.Headers.Add(new KV("Content-Type", pick));
                }
            }
        }
        s.Auth = AuthFor(op);
        var name2 = new[] { S(op["summary"]), S(op["operationId"]) }.FirstOrDefault(x => x.Length > 0) ?? $"{s.Method} {path}";
        return Node.Request(name2, s);
    }

    public ForeignImport.Result Run()
    {
        var title = S((root["info"] as JsonObject)?["title"]);
        AddVar("baseUrl", BaseUrl());
        var byTag = new Dictionary<string, List<Node>>(); var loose = new List<Node>();
        if (root["paths"] is JsonObject paths)
            foreach (var path in paths.Select(kv => kv.Key).OrderBy(k => k, StringComparer.Ordinal))
            {
                if (Deref(paths[path]) is not { } item) continue;
                foreach (var m in Methods)
                {
                    if (item[m] is not JsonObject op) continue;
                    var r = Request(path, m, op, item["parameters"] as JsonArray);
                    var tag = op["tags"] is JsonArray tg && tg.Count > 0 ? S(tg[0]) : "";
                    if (tag.Length > 0) { if (!byTag.TryGetValue(tag, out var l)) byTag[tag] = l = new(); l.Add(r); }
                    else loose.Add(r);
                }
            }
        var declared = ForeignImport.List(root["tags"]).Select(t => S(t["name"])).ToList();
        var tagOrder = declared.Where(byTag.ContainsKey).Distinct().Concat(byTag.Keys.Where(k => !declared.Contains(k)).OrderBy(k => k, StringComparer.Ordinal));
        var items = tagOrder.Select(t => Node.Folder(t, byTag[t])).Concat(loose).ToList();
        var vars = variableOrder.Select(v => new KV(v, variables[v])).ToList();
        return new ForeignImport.Result
        {
            Collection = new RequestCollection { Name = title.Length == 0 ? (swagger2 ? "Swagger" : "OpenAPI") : title, Variables = vars, Items = items },
            Format = swagger2 ? "Swagger 2" : "OpenAPI",
        };
    }
}
