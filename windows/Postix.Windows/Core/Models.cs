using System.Text.Json;
using System.Text.Json.Serialization;

namespace Postix.Core;

/// A row of a key/value table (params, headers, form fields, collection variables).
public sealed class KV
{
    public string Key { get; set; } = "";
    public string Value { get; set; } = "";
    public bool Enabled { get; set; } = true;
    /// form-data only: Value is a path to a local file, read on Send.
    public bool IsFile { get; set; }

    public KV() { }
    public KV(string key, string value, bool enabled = true, bool isFile = false) { Key = key; Value = value; Enabled = enabled; IsFile = isFile; }
    public KV Copy() => new(Key, Value, Enabled, IsFile);
}

public enum AuthType { none, bearer, basic, apikey, oauth2, digest, awsv4, jwt, ntlm }

/// How an OAuth 2.0 token is obtained.
public enum OAuthGrant { authorizationCode, clientCredentials, password }

public sealed class Auth
{
    public AuthType Type { get; set; } = AuthType.none;
    public string Token { get; set; } = "";
    public string Username { get; set; } = "";
    public string Password { get; set; } = "";
    public string ApiKey { get; set; } = "";
    public string ApiValue { get; set; } = "";
    /// API key goes to a header (true) or the query string (false).
    public bool ApiInHeader { get; set; } = true;

    // OAuth 2.0 (the token itself is kept apart, encrypted: OAuthTokenStore)
    public OAuthGrant OAuthGrant { get; set; } = OAuthGrant.authorizationCode;
    public string OAuthAuthUrl { get; set; } = "";
    public string OAuthTokenUrl { get; set; } = "";
    public string OAuthCallbackUrl { get; set; } = OAuth2.DefaultCallback;
    public string OAuthClientId { get; set; } = "";
    public string OAuthClientSecret { get; set; } = "";
    public string OAuthScope { get; set; } = "";
    /// PKCE (S256) for the authorization code grant.
    public bool OAuthPkce { get; set; } = true;
    /// Client id and secret as a Basic Auth header (true) or in the body (false).
    public bool OAuthClientAuthHeader { get; set; } = true;
    public string OAuthHeaderPrefix { get; set; } = "Bearer";
    /// Get or refresh the token by itself on Send when it is missing or expired.
    public bool OAuthAutoRefresh { get; set; } = true;

    // AWS Signature v4
    public string AwsAccessKey { get; set; } = "";
    public string AwsSecretKey { get; set; } = "";
    public string AwsRegion { get; set; } = "us-east-1";
    public string AwsService { get; set; } = "execute-api";
    public string AwsSessionToken { get; set; } = "";

    // JWT Bearer: signed at send time
    public string JwtAlgorithm { get; set; } = "HS256";
    public string JwtSecret { get; set; } = "";
    public bool JwtSecretBase64 { get; set; }
    public string JwtPrivateKey { get; set; } = "";
    public string JwtPayload { get; set; } = "{\n  \"sub\": \"1234567890\"\n}";
    /// Extra header fields as JSON; alg always follows JwtAlgorithm.
    public string JwtHeader { get; set; } = "{}";
    /// In the Authorization header (true) or a query parameter (false).
    public bool JwtInHeader { get; set; } = true;
    public string JwtHeaderPrefix { get; set; } = "Bearer";
    public string JwtQueryKey { get; set; } = "token";
    /// Adds "iat" (now) when the payload has none.
    public bool JwtAddIat { get; set; } = true;

    // NTLM (Username / Password above)
    public string NtlmDomain { get; set; } = "";
    public string NtlmWorkstation { get; set; } = "";

    public static string Title(AuthType t) => t switch
    {
        AuthType.none => "No Auth", AuthType.bearer => "Bearer Token", AuthType.basic => "Basic Auth", AuthType.apikey => "API Key",
        AuthType.oauth2 => "OAuth 2.0", AuthType.digest => "Digest Auth", AuthType.jwt => "JWT Bearer", AuthType.ntlm => "NTLM Authentication", _ => "AWS Signature",
    };
    public static string Title(OAuthGrant g) => g switch
    {
        OAuthGrant.clientCredentials => "Client Credentials", OAuthGrant.password => "Password Credentials", _ => "Authorization Code",
    };
}

public enum BodyMode { none, raw, urlencoded, formdata, binary, graphql }
public enum RawLanguage { json, text, javascript, html, xml }

public sealed class Body
{
    public BodyMode Mode { get; set; } = BodyMode.none;
    public string Raw { get; set; } = "";
    public RawLanguage Language { get; set; } = RawLanguage.json;
    public List<KV> Urlencoded { get; set; } = new();
    public List<KV> Form { get; set; } = new();
    public string BinaryPath { get; set; } = "";
    public string GraphqlQuery { get; set; } = "";
    public string GraphqlVariables { get; set; } = "";

    public static string ContentType(RawLanguage l) => l switch
    {
        RawLanguage.json => "application/json",
        RawLanguage.javascript => "application/javascript",
        RawLanguage.html => "text/html",
        RawLanguage.xml => "application/xml",
        _ => "text/plain",
    };
}

public sealed class RequestSettings
{
    public bool VerifySsl { get; set; } = true;
    public bool FollowRedirects { get; set; } = true;
    /// Milliseconds; null = 30 s.
    public int? TimeoutMs { get; set; }
}

/// Everything a request tab edits (as in Postman). {{variables}} stay in the text until Send.
public sealed class RequestSpec
{
    public string Method { get; set; } = "GET";
    public string Url { get; set; } = "";
    public List<KV> Headers { get; set; } = new();
    public Auth Auth { get; set; } = new();
    public Body Body { get; set; } = new();
    public RequestSettings Settings { get; set; } = new();
    /// Set for gRPC requests (method shows "GRPC"); null for HTTP.
    public Postix.Core.Grpc.GrpcSpec? Grpc { get; set; }
    [JsonIgnore] public bool IsGrpc => Grpc != null;

    public RequestSpec Copy() => Json.Clone(this);
}

public sealed class Scripts
{
    public string Pre { get; set; } = "";
    public string Post { get; set; } = "";
    [JsonIgnore] public bool IsEmpty => string.IsNullOrWhiteSpace(Pre) && string.IsNullOrWhiteSpace(Post);
}

/// A folder or a saved request inside a collection.
public sealed class Node
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public bool IsFolder { get; set; }
    public RequestSpec? Spec { get; set; }
    public Scripts Scripts { get; set; } = new();
    public List<Node> Items { get; set; } = new();
    /// Saved responses of a request (null when none, so old files stay as they were).
    public List<ResponseExample>? Examples { get; set; }
    /// Markdown description for the exported documentation (null when empty, so old files stay as they were).
    public string? Description { get; set; }
    [JsonIgnore] public string Desc { get => Description ?? ""; set => Description = string.IsNullOrEmpty(value) ? null : value; }

    public static Node Folder(string name, IEnumerable<Node>? items = null) => new() { Name = name, IsFolder = true, Items = items?.ToList() ?? new() };
    public static Node Request(string name, RequestSpec spec, Scripts? scripts = null) => new() { Name = name, Spec = spec, Scripts = scripts ?? new() };
}

public sealed class RequestCollection
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public List<KV> Variables { get; set; } = new();
    public Scripts Scripts { get; set; } = new();
    public List<Node> Items { get; set; } = new();
    /// Markdown description for the exported documentation (null when empty).
    public string? Description { get; set; }
    [JsonIgnore] public string Desc { get => Description ?? ""; set => Description = string.IsNullOrEmpty(value) ? null : value; }

    public IEnumerable<Node> AllNodes() => Walk(Items);
    static IEnumerable<Node> Walk(IEnumerable<Node> items)
    {
        foreach (var n in items)
        {
            yield return n;
            foreach (var c in Walk(n.Items)) yield return c;
        }
    }
    public Node? Find(Guid id) => AllNodes().FirstOrDefault(n => n.Id == id);

    /// The folders from the top down to the node (not including it), for script order.
    public List<Node> PathTo(Guid id)
    {
        var path = new List<Node>();
        bool Dfs(List<Node> items)
        {
            foreach (var n in items)
            {
                if (n.Id == id) return true;
                if (n.IsFolder) { path.Add(n); if (Dfs(n.Items)) return true; path.RemoveAt(path.Count - 1); }
            }
            return false;
        }
        return Dfs(Items) ? path : new();
    }

    /// Removes a node anywhere in the tree; returns it.
    public Node? Remove(Guid id)
    {
        Node? found = null;
        void Rm(List<Node> items)
        {
            var i = items.FindIndex(n => n.Id == id);
            if (i >= 0) { found = items[i]; items.RemoveAt(i); return; }
            foreach (var n in items) { Rm(n.Items); if (found != null) return; }
        }
        Rm(Items);
        return found;
    }

    public List<Node>? ParentList(Guid id)
    {
        List<Node>? hit = null;
        void Find(List<Node> items)
        {
            if (items.Any(n => n.Id == id)) { hit = items; return; }
            foreach (var n in items) { Find(n.Items); if (hit != null) return; }
        }
        Find(Items);
        return hit;
    }

    public Dictionary<string, string> VariableValues() =>
        Variables.Where(v => v.Enabled && v.Key.Length > 0).GroupBy(v => v.Key).ToDictionary(g => g.Key, g => g.Last().Value);
}

public enum EnvValueType
{
    @default,
    secret,
    [JsonStringEnumMemberName("pre-script")] preScript,
    [JsonStringEnumMemberName("post-script")] postScript,
}

/// One row of the environment table: Variable | Value | Type | on/off.
public sealed class EnvVariable
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Key { get; set; } = "";
    public string Value { get; set; } = "";
    public EnvValueType Type { get; set; } = EnvValueType.@default;
    public bool Enabled { get; set; } = true;

    public EnvVariable() { }
    public EnvVariable(string key, string value, EnvValueType type = EnvValueType.@default, bool enabled = true)
    { Key = key; Value = value; Type = type; Enabled = enabled; }
    [JsonIgnore] public bool IsScript => Type is EnvValueType.preScript or EnvValueType.postScript;
}

public sealed class RequestEnvironment
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public List<EnvVariable> Values { get; set; } = new();

    public Dictionary<string, string> Dictionary() => Dict(Values);
    public static Dictionary<string, string> Dict(IEnumerable<EnvVariable> rows) =>
        rows.Where(v => v.Enabled && !v.IsScript && v.Key.Length > 0).GroupBy(v => v.Key).ToDictionary(g => g.Key, g => g.Last().Value);

    /// Environment scripts in table order (they run before the collection's).
    public List<Scripts> ScriptChain() => Values.Where(v => v.Enabled && v.IsScript && v.Value.Trim().Length > 0)
        .Select(v => v.Type == EnvValueType.preScript ? new Scripts { Pre = v.Value } : new Scripts { Post = v.Value }).ToList();

    /// Brings back what scripts did (pm.environment.set/unset): changed values, new rows at the end, unset ones removed.
    public static void Update(List<EnvVariable> rows, Dictionary<string, string> store)
    {
        rows.RemoveAll(v => v.Enabled && !v.IsScript && v.Key.Length > 0 && !store.ContainsKey(v.Key));
        var seen = new HashSet<string>();
        foreach (var v in rows.Where(v => v.Enabled && !v.IsScript))
            if (store.TryGetValue(v.Key, out var val)) { v.Value = val; seen.Add(v.Key); }
        var known = rows.Where(v => !v.IsScript).Select(v => v.Key).ToHashSet();
        foreach (var k in store.Keys.OrderBy(k => k, StringComparer.Ordinal))
            if (!seen.Contains(k) && !known.Contains(k)) rows.Add(new EnvVariable(k, store[k]));
    }
}

public sealed class Workspace
{
    public List<RequestCollection> Collections { get; set; } = new();
    public List<RequestEnvironment> Environments { get; set; } = new();
    public List<EnvVariable> Globals { get; set; } = new();
    public Guid? ActiveEnvironmentId { get; set; }

    [JsonIgnore] public RequestEnvironment? ActiveEnvironment => Environments.FirstOrDefault(e => e.Id == ActiveEnvironmentId);
    public RequestCollection? CollectionContaining(Guid nodeId) => Collections.FirstOrDefault(c => c.Id == nodeId || c.Find(nodeId) != null);
}

public static class Json
{
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        WriteIndented = true,
        Converters = { new JsonStringEnumConverter() },
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };
    public static readonly JsonSerializerOptions Compact = new(Options) { WriteIndented = false };

    public static string Write<T>(T value, bool indented = true) => JsonSerializer.Serialize(value, indented ? Options : Compact);
    public static T? Read<T>(string text) => JsonSerializer.Deserialize<T>(text, Options);
    public static T Clone<T>(T value) => JsonSerializer.Deserialize<T>(JsonSerializer.Serialize(value, Compact), Options)!;
}
