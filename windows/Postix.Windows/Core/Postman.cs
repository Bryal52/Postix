using System.Text.Json;
using System.Text.Json.Nodes;

namespace Postix.Core;

/// Postman collection v2.1 and environment files: import and export.
public static class Postman
{
    public sealed record ImportResult(RequestCollection? Collection, RequestEnvironment? Environment, RequestSpec? Request, string? Note);

    /// Detects what the text is: a collection, an environment or a curl command.
    public static ImportResult Import(string text)
    {
        if (Curl.LooksLikeCurl(text)) return new(null, null, Curl.Parse(text).Spec, null);
        JsonNode? root;
        try { root = JsonNode.Parse(text); } catch { throw new InvalidDataException("The file is not JSON and not a curl command"); }
        if (root is JsonObject o && o["info"] != null && o["item"] != null)
        {
            var c = ImportCollection(o);
            return new(c, null, null, Notes(c));
        }
        if (root is JsonObject e && e["values"] is JsonArray)
        {
            var env = ImportEnvironment(e);
            var scripts = env.Values.Count(v => v.IsScript);
            return new(null, env, null, scripts > 0 ? $"Has {scripts} script(s) that run on Send and can read your variables. Review them if the file is not yours." : null);
        }
        throw new InvalidDataException("Not a Postman collection (v2) or environment");
    }

    static string S(JsonNode? n) => n switch
    {
        null => "",
        JsonValue v when v.TryGetValue<string>(out var s) => s,
        JsonValue v => v.ToJsonString(),
        _ => n.ToJsonString(),
    };

    static string Script(JsonNode? events, string listen)
    {
        if (events is not JsonArray a) return "";
        var parts = new List<string>();
        foreach (var ev in a.OfType<JsonObject>().Where(e => S(e["listen"]) == listen))
        {
            var exec = ev["script"]?["exec"];
            parts.Add(exec is JsonArray lines ? string.Join("\n", lines.Select(S)) : S(exec));
        }
        return string.Join("\n", parts).Trim('\n');
    }

    static Auth? ReadAuth(JsonNode? n)
    {
        if (n is not JsonObject o) return null;
        string Get(string kind, string key) => (o[kind] as JsonArray)?.OfType<JsonObject>().FirstOrDefault(x => S(x["key"]) == key)?["value"] is { } v ? S(v) : "";
        return S(o["type"]) switch
        {
            "bearer" => new Auth { Type = AuthType.bearer, Token = Get("bearer", "token") },
            "basic" => new Auth { Type = AuthType.basic, Username = Get("basic", "username"), Password = Get("basic", "password") },
            "apikey" => new Auth { Type = AuthType.apikey, ApiKey = Get("apikey", "key"), ApiValue = Get("apikey", "value"), ApiInHeader = Get("apikey", "in") != "query" },
            "digest" => new Auth { Type = AuthType.digest, Username = Get("digest", "username"), Password = Get("digest", "password") },
            "jwt" => new Auth
            {
                Type = AuthType.jwt,
                JwtAlgorithm = JwtAlgorithms.All.Contains(Get("jwt", "algorithm").ToUpperInvariant()) ? Get("jwt", "algorithm").ToUpperInvariant() : "HS256",
                JwtSecret = Get("jwt", "secret"), JwtSecretBase64 = Get("jwt", "isSecretBase64Encoded") == "true", JwtPrivateKey = Get("jwt", "privateKey"),
                JwtPayload = Get("jwt", "payload") is { Length: > 0 } pl ? pl : new Auth().JwtPayload,
                JwtHeader = Get("jwt", "header") is { Length: > 0 } hd ? hd : "{}",
                JwtInHeader = Get("jwt", "addTokenTo") != "queryParam",
                JwtHeaderPrefix = Get("jwt", "headerPrefix") is { Length: > 0 } px || Get("jwt", "addTokenTo") == "header" ? Get("jwt", "headerPrefix") : "Bearer",
                JwtQueryKey = Get("jwt", "queryParamKey") is { Length: > 0 } qk ? qk : "token",
            },
            "ntlm" => new Auth { Type = AuthType.ntlm, Username = Get("ntlm", "username"), Password = Get("ntlm", "password"), NtlmDomain = Get("ntlm", "domain"), NtlmWorkstation = Get("ntlm", "workstation") },
            "awsv4" => new Auth
            {
                Type = AuthType.awsv4, AwsAccessKey = Get("awsv4", "accessKey"), AwsSecretKey = Get("awsv4", "secretKey"), AwsSessionToken = Get("awsv4", "sessionToken"),
                AwsRegion = Get("awsv4", "region") is { Length: > 0 } rg ? rg : "us-east-1", AwsService = Get("awsv4", "service") is { Length: > 0 } sv ? sv : "execute-api",
            },
            "oauth2" => new Auth
            {
                Type = AuthType.oauth2,
                OAuthGrant = Get("oauth2", "grant_type") switch { "client_credentials" => OAuthGrant.clientCredentials, "password_credentials" => OAuthGrant.password, _ => OAuthGrant.authorizationCode },
                OAuthPkce = Get("oauth2", "grant_type") is "authorization_code_with_pkce" or "",
                OAuthAuthUrl = Get("oauth2", "authUrl"), OAuthTokenUrl = Get("oauth2", "accessTokenUrl"),
                OAuthCallbackUrl = Get("oauth2", "redirect_uri") is { Length: > 0 } cb ? cb : OAuth2.DefaultCallback,
                OAuthClientId = Get("oauth2", "clientId"), OAuthClientSecret = Get("oauth2", "clientSecret"), OAuthScope = Get("oauth2", "scope"),
                OAuthClientAuthHeader = Get("oauth2", "client_authentication") != "body",
                OAuthHeaderPrefix = Get("oauth2", "headerPrefix") is { Length: > 0 } hp ? hp : "Bearer",
                Username = Get("oauth2", "username"), Password = Get("oauth2", "password"),
            },
            _ => new Auth(),
        };
    }

    /// Postman's auth parameter list, keys sorted (a stable file).
    static JsonObject AuthOut(string type, SortedDictionary<string, string> values) => new()
    {
        ["type"] = type,
        [type] = new JsonArray(values.Select(kv => (JsonNode)new JsonObject { ["key"] = kv.Key, ["value"] = kv.Value, ["type"] = "string" }).ToArray()),
    };

    static List<KV> Rows(JsonNode? n) => n is JsonArray a
        ? a.OfType<JsonObject>().Select(r => new KV(S(r["key"]), S(r["value"]), !(r["disabled"]?.GetValue<bool>() ?? false))).ToList()
        : new();

    public static RequestCollection ImportCollection(JsonObject root)
    {
        var c = new RequestCollection
        {
            Name = S(root["info"]?["name"]) is { Length: > 0 } n ? n : "Imported",
            Variables = Rows(root["variable"]),
            Scripts = new Scripts { Pre = Script(root["event"], "prerequest"), Post = Script(root["event"], "test") },
        };
        var auth = ReadAuth(root["auth"]);
        c.Items = Items(root["item"], auth);
        c.Desc = Description(root["info"]?["description"]);
        return c;
    }

    /// A description is a string, or {"content": "...", "type": "text/markdown"}.
    static string Description(JsonNode? n) => n switch
    {
        JsonValue => S(n),
        JsonObject o => S(o["content"]),
        _ => "",
    };

    static List<Node> Items(JsonNode? items, Auth? inherited)
    {
        var list = new List<Node>();
        if (items is not JsonArray a) return list;
        foreach (var it in a.OfType<JsonObject>())
        {
            var scripts = new Scripts { Pre = Script(it["event"], "prerequest"), Post = Script(it["event"], "test") };
            if (it["item"] is JsonArray)
            {
                var f = Node.Folder(S(it["name"]), Items(it["item"], ReadAuth(it["auth"]) ?? inherited));
                f.Scripts = scripts;
                f.Desc = Description(it["description"]);
                list.Add(f);
                continue;
            }
            var r = it["request"];
            var spec = new RequestSpec();
            if (r is JsonValue) spec.Url = S(r);
            else if (r is JsonObject ro)
            {
                spec.Method = S(ro["method"]) is { Length: > 0 } m ? m.ToUpperInvariant() : "GET";
                spec.Url = ro["url"] is JsonObject u ? S(u["raw"]) : S(ro["url"]);
                spec.Headers = Rows(ro["header"]);
                spec.Auth = ReadAuth(ro["auth"]) ?? Json.Clone(inherited ?? new Auth());
                if (ro["body"] is JsonObject b)
                {
                    switch (S(b["mode"]))
                    {
                        case "raw":
                            spec.Body.Mode = BodyMode.raw;
                            spec.Body.Raw = S(b["raw"]);
                            spec.Body.Language = S(b["options"]?["raw"]?["language"]) switch
                            {
                                "json" => RawLanguage.json, "xml" => RawLanguage.xml, "html" => RawLanguage.html, "javascript" => RawLanguage.javascript, _ => RawLanguage.text,
                            };
                            if (spec.Body.Language == RawLanguage.text && spec.Body.Raw.TrimStart() is var t && (t.StartsWith('{') || t.StartsWith('['))) spec.Body.Language = RawLanguage.json;
                            break;
                        case "urlencoded": spec.Body.Mode = BodyMode.urlencoded; spec.Body.Urlencoded = Rows(b["urlencoded"]); break;
                        case "formdata":
                            spec.Body.Mode = BodyMode.formdata;
                            spec.Body.Form = (b["formdata"] as JsonArray)?.OfType<JsonObject>().Select(f =>
                            {
                                var file = S(f["type"]) == "file";
                                var src = f["src"] is JsonArray sa ? S(sa.FirstOrDefault()) : S(f["src"]);
                                return new KV(S(f["key"]), file ? src : S(f["value"]), !(f["disabled"]?.GetValue<bool>() ?? false), file);
                            }).ToList() ?? new();
                            break;
                        case "file": spec.Body.Mode = BodyMode.binary; spec.Body.BinaryPath = S(b["file"]?["src"]); break;
                        case "graphql":
                            spec.Body.Mode = BodyMode.graphql;
                            spec.Body.GraphqlQuery = S(b["graphql"]?["query"]);
                            spec.Body.GraphqlVariables = S(b["graphql"]?["variables"]);
                            break;
                    }
                }
            }
            var node = Node.Request(S(it["name"]) is { Length: > 0 } name ? name : spec.Url, spec, scripts);
            node.Examples = PostmanExamples.Import(it["response"], spec);
            // Postix's own gRPC requests ride along under a key Postman ignores (same as the Mac).
            if (it["postixGrpc"] is JsonObject g)
            {
                try { spec.Grpc = JsonSerializer.Deserialize<Postix.Core.Grpc.GrpcSpec>(g.ToJsonString(), Json.Options); spec.Method = "GRPC"; } catch { }
            }
            // Postman keeps a request's description on its "request"; some exports put it on the item.
            node.Desc = Description((r as JsonObject)?["description"]);
            if (node.Desc.Length == 0) node.Desc = Description(it["description"]);
            list.Add(node);
        }
        return list;
    }

    public static string ExportCollection(RequestCollection c)
    {
        var root = new JsonObject
        {
            ["info"] = new JsonObject { ["_postman_id"] = c.Id.ToString(), ["name"] = c.Name, ["schema"] = "https://schema.getpostman.com/json/collection/v2.1.0/collection.json" },
            ["item"] = new JsonArray(c.Items.Select(ExportNode).ToArray()),
        };
        if (c.Desc.Length > 0) root["info"]!["description"] = c.Desc;
        if (Events(c.Scripts) is { } ev) root["event"] = ev;
        if (c.Variables.Count > 0) root["variable"] = RowsOut(c.Variables);
        return root.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
    }

    static JsonArray? Events(Scripts s)
    {
        var a = new JsonArray();
        JsonObject E(string listen, string code) => new() { ["listen"] = listen, ["script"] = new JsonObject { ["type"] = "text/javascript", ["exec"] = new JsonArray(code.Split('\n').Select(l => (JsonNode)l).ToArray()) } };
        if (s.Pre.Trim().Length > 0) a.Add(E("prerequest", s.Pre));
        if (s.Post.Trim().Length > 0) a.Add(E("test", s.Post));
        return a.Count > 0 ? a : null;
    }

    static JsonArray RowsOut(List<KV> rows) => new(rows.Select(r =>
    {
        var o = new JsonObject { ["key"] = r.Key, ["value"] = r.Value };
        if (!r.Enabled) o["disabled"] = true;
        return (JsonNode)o;
    }).ToArray());

    static JsonNode ExportNode(Node n)
    {
        var o = new JsonObject { ["name"] = n.Name };
        if (n.IsFolder) { o["item"] = new JsonArray(n.Items.Select(ExportNode).ToArray()); if (n.Desc.Length > 0) o["description"] = n.Desc; }
        else
        {
            var s = n.Spec ?? new RequestSpec();
            var r = new JsonObject { ["method"] = s.Method, ["header"] = RowsOut(s.Headers), ["url"] = new JsonObject { ["raw"] = s.Url } };
            switch (s.Auth.Type)
            {
                case AuthType.bearer: r["auth"] = new JsonObject { ["type"] = "bearer", ["bearer"] = new JsonArray(new JsonObject { ["key"] = "token", ["value"] = s.Auth.Token, ["type"] = "string" }) }; break;
                case AuthType.basic:
                    r["auth"] = new JsonObject { ["type"] = "basic", ["basic"] = new JsonArray(new JsonObject { ["key"] = "username", ["value"] = s.Auth.Username }, new JsonObject { ["key"] = "password", ["value"] = s.Auth.Password }) }; break;
                case AuthType.apikey:
                    r["auth"] = new JsonObject { ["type"] = "apikey", ["apikey"] = new JsonArray(new JsonObject { ["key"] = "key", ["value"] = s.Auth.ApiKey }, new JsonObject { ["key"] = "value", ["value"] = s.Auth.ApiValue }, new JsonObject { ["key"] = "in", ["value"] = s.Auth.ApiInHeader ? "header" : "query" }) }; break;
                case AuthType.digest: r["auth"] = AuthOut("digest", new() { ["username"] = s.Auth.Username, ["password"] = s.Auth.Password }); break;
                case AuthType.jwt:
                    r["auth"] = AuthOut("jwt", new()
                    {
                        ["algorithm"] = s.Auth.JwtAlgorithm, ["secret"] = s.Auth.JwtSecret, ["isSecretBase64Encoded"] = s.Auth.JwtSecretBase64 ? "true" : "false",
                        ["privateKey"] = s.Auth.JwtPrivateKey, ["payload"] = s.Auth.JwtPayload, ["header"] = s.Auth.JwtHeader,
                        ["addTokenTo"] = s.Auth.JwtInHeader ? "header" : "queryParam", ["headerPrefix"] = s.Auth.JwtHeaderPrefix, ["queryParamKey"] = s.Auth.JwtQueryKey,
                    }); break;
                case AuthType.ntlm:
                    r["auth"] = AuthOut("ntlm", new() { ["username"] = s.Auth.Username, ["password"] = s.Auth.Password, ["domain"] = s.Auth.NtlmDomain, ["workstation"] = s.Auth.NtlmWorkstation }); break;
                case AuthType.awsv4:
                    r["auth"] = AuthOut("awsv4", new() { ["accessKey"] = s.Auth.AwsAccessKey, ["secretKey"] = s.Auth.AwsSecretKey, ["region"] = s.Auth.AwsRegion, ["service"] = s.Auth.AwsService, ["sessionToken"] = s.Auth.AwsSessionToken }); break;
                case AuthType.oauth2:
                    var a = s.Auth;
                    var grant = a.OAuthGrant switch { OAuthGrant.clientCredentials => "client_credentials", OAuthGrant.password => "password_credentials", _ => a.OAuthPkce ? "authorization_code_with_pkce" : "authorization_code" };
                    r["auth"] = AuthOut("oauth2", new()
                    {
                        ["grant_type"] = grant, ["authUrl"] = a.OAuthAuthUrl, ["accessTokenUrl"] = a.OAuthTokenUrl, ["redirect_uri"] = a.OAuthCallbackUrl,
                        ["clientId"] = a.OAuthClientId, ["clientSecret"] = a.OAuthClientSecret, ["scope"] = a.OAuthScope,
                        ["client_authentication"] = a.OAuthClientAuthHeader ? "header" : "body", ["headerPrefix"] = a.OAuthHeaderPrefix, ["username"] = a.Username, ["password"] = a.Password,
                    }); break;
            }
            var b = s.Body;
            switch (b.Mode)
            {
                case BodyMode.raw: r["body"] = new JsonObject { ["mode"] = "raw", ["raw"] = b.Raw, ["options"] = new JsonObject { ["raw"] = new JsonObject { ["language"] = b.Language.ToString() } } }; break;
                case BodyMode.urlencoded: r["body"] = new JsonObject { ["mode"] = "urlencoded", ["urlencoded"] = RowsOut(b.Urlencoded) }; break;
                case BodyMode.formdata:
                    r["body"] = new JsonObject
                    {
                        ["mode"] = "formdata",
                        ["formdata"] = new JsonArray(b.Form.Select(f =>
                        {
                            var x = new JsonObject { ["key"] = f.Key };
                            if (f.IsFile) { x["type"] = "file"; x["src"] = f.Value; } else { x["type"] = "text"; x["value"] = f.Value; }
                            if (!f.Enabled) x["disabled"] = true;
                            return (JsonNode)x;
                        }).ToArray()),
                    };
                    break;
                case BodyMode.binary: r["body"] = new JsonObject { ["mode"] = "file", ["file"] = new JsonObject { ["src"] = b.BinaryPath } }; break;
                case BodyMode.graphql: r["body"] = new JsonObject { ["mode"] = "graphql", ["graphql"] = new JsonObject { ["query"] = b.GraphqlQuery, ["variables"] = b.GraphqlVariables } }; break;
            }
            if (n.Desc.Length > 0) r["description"] = n.Desc;
            o["request"] = r;
            if (n.Examples is { Count: > 0 } ex) o["response"] = PostmanExamples.Export(ex);
            if (n.Spec?.Grpc is { } grpc) o["postixGrpc"] = JsonNode.Parse(JsonSerializer.Serialize(grpc, Json.Compact));
        }
        if (Events(n.Scripts) is { } ev) o["event"] = ev;
        return o;
    }

    public static RequestEnvironment ImportEnvironment(JsonObject root)
    {
        var env = new RequestEnvironment { Name = S(root["name"]) is { Length: > 0 } n ? n : "Imported" };
        foreach (var row in (root["values"] as JsonArray ?? new()).OfType<JsonObject>())
        {
            var v = new EnvVariable(S(row["key"]), S(row["value"]), enabled: row["enabled"]?.GetValue<bool>() ?? true);
            v.Type = S(row["_postix_type"]) switch
            {
                "pre-script" => EnvValueType.preScript, "post-script" => EnvValueType.postScript,
                _ => S(row["type"]) == "secret" ? EnvValueType.secret : EnvValueType.@default,
            };
            env.Values.Add(v);
        }
        return env;
    }

    /// Postman knows only "default" and "secret": a script row goes out as a plain variable holding the code,
    /// with its kind kept in `_postix_type`. Secret values are included, as Postman does.
    public static string ExportEnvironment(RequestEnvironment e)
    {
        var root = new JsonObject
        {
            ["id"] = e.Id.ToString(), ["name"] = e.Name, ["_postman_variable_scope"] = "environment",
            ["values"] = new JsonArray(e.Values.Select(v =>
            {
                var o = new JsonObject { ["key"] = v.Key, ["value"] = v.Value, ["type"] = v.Type == EnvValueType.secret ? "secret" : "default", ["enabled"] = v.Enabled };
                if (v.IsScript) o["_postix_type"] = v.Type == EnvValueType.preScript ? "pre-script" : "post-script";
                return (JsonNode)o;
            }).ToArray()),
        };
        return root.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
    }

    /// What to warn about after importing someone else's collection.
    public static string? Notes(RequestCollection c)
    {
        var nodes = c.AllNodes().ToList();
        var scripts = (c.Scripts.IsEmpty ? 0 : 1) + nodes.Count(n => !n.Scripts.IsEmpty);
        var files = nodes.Count(n => n.Spec is { } s && (s.Body.Mode == BodyMode.binary && s.Body.BinaryPath.Length > 0 || s.Body.Mode == BodyMode.formdata && s.Body.Form.Any(f => f.IsFile)));
        var parts = new List<string>();
        if (scripts > 0) parts.Add($"{scripts} script(s) that run on Send and can read your variables");
        if (files > 0) parts.Add($"{files} request(s) that upload local files");
        // Server certificates not checked (HTTP "verify SSL" off, gRPC "allow self-signed").
        var noVerify = nodes.Count(n => n.Spec is { } s && (!s.Settings.VerifySsl || s.Grpc?.Insecure == true));
        if (noVerify > 0) parts.Add($"{noVerify} request(s) that don't check the server's certificate");
        return parts.Count == 0 ? null : "Has " + string.Join(" and ", parts) + ". Review them if the file is not yours.";
    }
}
