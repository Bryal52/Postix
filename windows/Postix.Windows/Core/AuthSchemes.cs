using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Postix.Core;

/// A token from an OAuth 2.0 server.
public sealed class OAuthToken
{
    public string AccessToken { get; set; } = "";
    public string? RefreshToken { get; set; }
    public string? TokenType { get; set; }
    public string? Scope { get; set; }
    public DateTime? ExpiresAt { get; set; }
    public DateTime ObtainedAt { get; set; } = DateTime.UtcNow;
    /// Expired, or expires within `margin` seconds.
    public bool IsExpired(double margin = 30) => ExpiresAt is { } e && (e - DateTime.UtcNow).TotalSeconds <= margin;
}

public sealed class OAuthException(string message) : Exception(message);

public static class OAuth2
{
    /// A loopback address (RFC 8252): Postix listens there for the browser's redirect.
    public const string DefaultCallback = "http://127.0.0.1:53682/callback";
    public const string NeedsBrowser = "OAuth 2.0: no token yet. Open Authorization and press Get New Access Token.";

    public static Auth Resolved(Auth a, Func<string, string> fill)
    {
        var r = Json.Clone(a);
        r.OAuthAuthUrl = fill(a.OAuthAuthUrl).Trim(); r.OAuthTokenUrl = fill(a.OAuthTokenUrl).Trim(); r.OAuthCallbackUrl = fill(a.OAuthCallbackUrl).Trim();
        r.OAuthClientId = fill(a.OAuthClientId); r.OAuthClientSecret = fill(a.OAuthClientSecret); r.OAuthScope = fill(a.OAuthScope);
        r.Username = fill(a.Username); r.Password = fill(a.Password); r.OAuthHeaderPrefix = fill(a.OAuthHeaderPrefix);
        return r;
    }

    /// Which saved token belongs to these (filled-in) settings: same server, client, scope, grant and user.
    public static string TokenKey(Auth a)
    {
        var id = string.Join("\n", a.OAuthTokenUrl, a.OAuthClientId, a.OAuthScope, a.OAuthGrant.ToString(), a.OAuthGrant == OAuthGrant.password ? a.Username : "");
        return Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(id)))[..32];
    }

    public static string MakeVerifier()
    {
        const string chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~";
        return new string(Enumerable.Range(0, 64).Select(_ => chars[RandomNumberGenerator.GetInt32(chars.Length)]).ToArray());
    }
    public static string Challenge(string verifier) => Base64Url(SHA256.HashData(Encoding.UTF8.GetBytes(verifier)));
    public static string Base64Url(byte[] d) => Convert.ToBase64String(d).Replace('+', '-').Replace('/', '_').TrimEnd('=');
    static string Form(string s) => Uri.EscapeDataString(s);

    static bool IsHttp(string url, out Uri uri) =>
        Uri.TryCreate(url, UriKind.Absolute, out uri!) && (uri.Scheme == Uri.UriSchemeHttp || uri.Scheme == Uri.UriSchemeHttps);

    /// Where to send the browser for the authorization code grant.
    public static Uri AuthorizationUrl(Auth a, string state, string? verifier)
    {
        if (a.OAuthAuthUrl.Length == 0) throw new OAuthException("OAuth 2.0: Auth URL is empty");
        if (a.OAuthClientId.Length == 0) throw new OAuthException("OAuth 2.0: Client ID is empty");
        var q = new List<(string, string)> { ("response_type", "code"), ("client_id", a.OAuthClientId), ("redirect_uri", a.OAuthCallbackUrl) };
        if (a.OAuthScope.Length > 0) q.Add(("scope", a.OAuthScope));
        q.Add(("state", state));
        if (verifier != null) { q.Add(("code_challenge", Challenge(verifier))); q.Add(("code_challenge_method", "S256")); }
        var url = a.OAuthAuthUrl + (a.OAuthAuthUrl.Contains('?') ? "&" : "?") + string.Join("&", q.Select(p => Form(p.Item1) + "=" + Form(p.Item2)));
        if (!IsHttp(url, out var u)) throw new OAuthException("OAuth 2.0: Auth URL must start with https://");
        return u;
    }

    /// The code (or the server's error) in the URL the browser was sent back to.
    public static string CodeFromCallback(string text, string state)
    {
        var t = text.Trim();
        var qi = t.IndexOf('?');
        if (qi < 0)
        {
            if (t.Length > 0 && !t.Contains(' ') && !t.Contains('/')) return t;   // just the code, pasted by hand
            throw new OAuthException("OAuth 2.0: no code in the redirect");
        }
        var q = t[(qi + 1)..].Split('#')[0].Split('&', StringSplitOptions.RemoveEmptyEntries)
            .Select(p => p.Split('=', 2)).GroupBy(p => Uri.UnescapeDataString(p[0]))
            .ToDictionary(g => g.Key, g => g.First().Length > 1 ? Uri.UnescapeDataString(g.First()[1].Replace('+', ' ')) : "");
        if (q.TryGetValue("error", out var e)) throw new OAuthException("OAuth 2.0 server: " + e + (q.TryGetValue("error_description", out var d) ? ": " + d : ""));
        if (!q.TryGetValue("state", out var st) || st != state) throw new OAuthException("OAuth 2.0: the redirect's state doesn't match (not this sign-in?)");
        if (!q.TryGetValue("code", out var code) || code.Length == 0) throw new OAuthException("OAuth 2.0: no code in the redirect");
        return code;
    }

    /// The token request (POST, form body) for a grant (code/verifier for the authorization code) or a refresh.
    public static ResolvedRequest TokenRequest(Auth a, string? code = null, string? verifier = null, string? refresh = null)
    {
        if (a.OAuthTokenUrl.Length == 0) throw new OAuthException("OAuth 2.0: Access Token URL is empty");
        if (!IsHttp(a.OAuthTokenUrl, out var url)) throw new OAuthException("OAuth 2.0: Access Token URL must start with https://");
        var p = new List<(string, string)>();
        if (refresh != null) p.AddRange([("grant_type", "refresh_token"), ("refresh_token", refresh)]);
        else
        {
            switch (a.OAuthGrant)
            {
                case OAuthGrant.clientCredentials: p.Add(("grant_type", "client_credentials")); break;
                case OAuthGrant.password:
                    if (a.Username.Length == 0) throw new OAuthException("OAuth 2.0: Username is empty");
                    p.AddRange([("grant_type", "password"), ("username", a.Username), ("password", a.Password)]); break;
                default:
                    if (code == null) throw new OAuthException(NeedsBrowser);
                    p.AddRange([("grant_type", "authorization_code"), ("code", code), ("redirect_uri", a.OAuthCallbackUrl)]);
                    if (verifier != null) p.Add(("code_verifier", verifier));
                    break;
            }
            if (a.OAuthScope.Length > 0 && a.OAuthGrant != OAuthGrant.authorizationCode) p.Add(("scope", a.OAuthScope));
        }
        var r = new ResolvedRequest { Method = "POST", Url = url, FollowRedirects = false };
        r.Headers.Add(new("Content-Type", "application/x-www-form-urlencoded"));
        r.Headers.Add(new("Accept", "application/json"));
        if (a.OAuthClientAuthHeader)
            r.Headers.Add(new("Authorization", "Basic " + Convert.ToBase64String(Encoding.UTF8.GetBytes(Form(a.OAuthClientId) + ":" + Form(a.OAuthClientSecret)))));
        else
        {
            p.Add(("client_id", a.OAuthClientId));
            if (a.OAuthClientSecret.Length > 0) p.Add(("client_secret", a.OAuthClientSecret));
        }
        r.Body = Encoding.UTF8.GetBytes(string.Join("&", p.Select(x => Form(x.Item1) + "=" + Form(x.Item2))));
        return r;
    }

    /// The token in a token response (JSON, or form-encoded).
    public static OAuthToken ParseToken(HttpResult r, string? keepRefresh = null)
    {
        var o = new Dictionary<string, string>();
        try
        {
            using var doc = JsonDocument.Parse(r.Body);
            if (doc.RootElement.ValueKind == JsonValueKind.Object)
                foreach (var p in doc.RootElement.EnumerateObject())
                    o[p.Name] = p.Value.ValueKind == JsonValueKind.String ? p.Value.GetString()! : p.Value.GetRawText();
        }
        catch
        {
            foreach (var part in r.Text.Split('&', StringSplitOptions.RemoveEmptyEntries))
            {
                var kv = part.Split('=', 2);
                if (kv.Length == 2) o[Uri.UnescapeDataString(kv[0])] = Uri.UnescapeDataString(kv[1]);
            }
        }
        if (o.TryGetValue("error", out var e)) throw new OAuthException("OAuth 2.0 server: " + e + (o.TryGetValue("error_description", out var d) ? ": " + d : ""));
        if (r.Status is < 200 or >= 300 || !o.TryGetValue("access_token", out var at) || at.Length == 0)
            throw new OAuthException("OAuth 2.0 server: " + (r.Status >= 300 ? "HTTP " + r.Status : "no access_token in the answer"));
        DateTime? exp = o.TryGetValue("expires_in", out var ei) && double.TryParse(ei, System.Globalization.CultureInfo.InvariantCulture, out var n) ? DateTime.UtcNow.AddSeconds(n) : null;
        return new OAuthToken
        {
            AccessToken = at, RefreshToken = o.TryGetValue("refresh_token", out var rt) ? rt : keepRefresh,
            TokenType = o.GetValueOrDefault("token_type"), Scope = o.GetValueOrDefault("scope"), ExpiresAt = exp,
        };
    }

    public static async Task<OAuthToken> Fetch(Auth a, OAuthTokenStore store, bool verifySsl, CancellationToken cancel, string? code = null, string? verifier = null, string? refresh = null)
    {
        var req = TokenRequest(a, code, verifier, refresh);
        req.VerifySsl = verifySsl;
        var res = await Http.Send(req, cancel);
        var t = ParseToken(res, refresh);
        store.Set(TokenKey(a), t);
        Log.Info("oauth", "Token received (" + a.OAuthGrant + (refresh == null ? "" : ", refreshed") + ")");
        return t;
    }

    /// The token to send: the saved one, refreshed or fetched by itself when allowed.
    public static async Task<OAuthToken> Token(Auth a, OAuthTokenStore store, bool verifySsl, CancellationToken cancel)
    {
        var key = TokenKey(a);
        var saved = store.Get(key);
        if (saved != null && !saved.IsExpired()) return saved;
        if (a.OAuthAutoRefresh)
        {
            if (saved?.RefreshToken is { } rt)
            {
                try { return await Fetch(a, store, verifySsl, cancel, refresh: rt); } catch (OperationCanceledException) { throw; } catch { }
            }
            if (a.OAuthGrant != OAuthGrant.authorizationCode) return await Fetch(a, store, verifySsl, cancel);
        }
        return saved ?? throw new OAuthException(NeedsBrowser);
    }
}

/// OAuth 2.0 tokens, kept apart from collections and always encrypted (DPAPI on Windows).
public sealed class OAuthTokenStore(string? file = null, ISecretBox? box = null)
{
    readonly object gate = new();
    Dictionary<string, OAuthToken>? tokens;

    /// The app's store (set at launch); in memory until then.
    public static OAuthTokenStore Shared { get; set; } = new();

    Dictionary<string, OAuthToken> All()
    {
        if (tokens != null) return tokens;
        tokens = new();
        if (file != null && box != null && Sealed.Read(box, file) is { } json)
        {
            try { tokens = JsonSerializer.Deserialize<Dictionary<string, OAuthToken>>(json, Json.Options) ?? new(); } catch { }
        }
        return tokens;
    }

    public OAuthToken? Get(string key) { lock (gate) return All().GetValueOrDefault(key); }

    public void Set(string key, OAuthToken? token)
    {
        lock (gate)
        {
            var all = All();
            if (token == null) all.Remove(key); else all[key] = token;
            if (file != null && box != null)
            {
                try { Directory.CreateDirectory(Path.GetDirectoryName(file)!); Sealed.Write(box, file, JsonSerializer.Serialize(all, Json.Compact)); }
                catch (Exception e) { Log.Error("oauth", "Tokens not saved: " + e.GetType().Name); }
            }
        }
    }
}

/// Digest (RFC 7616): answering the server's 401 challenge.
public static class DigestAuth
{
    public sealed record Challenge(string Realm, string Nonce, string? Opaque, string Algorithm, string? Qop);

    public static Challenge? Parse(string? header)
    {
        var h = (header ?? "").Trim();
        if (!h.StartsWith("digest ", StringComparison.OrdinalIgnoreCase)) return null;
        var p = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (Match m in Regex.Matches(h[7..], "([A-Za-z0-9_-]+)\\s*=\\s*(?:\"((?:[^\"\\\\]|\\\\.)*)\"|([^,\\s]+))"))
            p[m.Groups[1].Value] = m.Groups[2].Success ? m.Groups[2].Value : m.Groups[3].Value;
        if (!p.TryGetValue("nonce", out var nonce)) return null;
        var qop = p.TryGetValue("qop", out var q) && q.Split(',').Select(x => x.Trim()).Contains("auth") ? "auth" : null;
        return new(p.GetValueOrDefault("realm") ?? "", nonce, p.GetValueOrDefault("opaque"), p.GetValueOrDefault("algorithm") ?? "MD5", qop);
    }

    static string H(string s, string alg) => Convert.ToHexStringLower(alg.StartsWith("SHA-256", StringComparison.OrdinalIgnoreCase)
        ? SHA256.HashData(Encoding.UTF8.GetBytes(s)) : MD5.HashData(Encoding.UTF8.GetBytes(s)));

    public static string Authorization(Challenge c, string method, string uri, string user, string password, string? cnonce = null, int nc = 1)
    {
        cnonce ??= Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(8));
        var ha1 = H($"{user}:{c.Realm}:{password}", c.Algorithm);
        if (c.Algorithm.EndsWith("-sess", StringComparison.OrdinalIgnoreCase)) ha1 = H($"{ha1}:{c.Nonce}:{cnonce}", c.Algorithm);
        var ha2 = H($"{method}:{uri}", c.Algorithm);
        var ncs = nc.ToString("x8");
        var response = c.Qop != null ? H($"{ha1}:{c.Nonce}:{ncs}:{cnonce}:auth:{ha2}", c.Algorithm) : H($"{ha1}:{c.Nonce}:{ha2}", c.Algorithm);
        static string Q(string s) => "\"" + s.Replace("\\", "\\\\").Replace("\"", "\\\"") + "\"";
        var parts = new List<string> { $"username={Q(user)}", $"realm={Q(c.Realm)}", $"nonce={Q(c.Nonce)}", $"uri={Q(uri)}", $"algorithm={c.Algorithm}" };
        if (c.Qop != null) parts.AddRange(["qop=auth", $"nc={ncs}", $"cnonce={Q(cnonce)}"]);
        parts.Add($"response={Q(response)}");
        if (c.Opaque != null) parts.Add($"opaque={Q(c.Opaque)}");
        return "Digest " + string.Join(", ", parts);
    }

    public static string Uri(Uri u) => (u.AbsolutePath.Length == 0 ? "/" : u.AbsolutePath) + u.Query;
}

/// AWS Signature Version 4.
public static class AwsSigV4
{
    static string Enc(string s) => System.Uri.EscapeDataString(s);
    static string Hex(byte[] b) => Convert.ToHexStringLower(b);

    public static void Sign(ResolvedRequest r, string accessKey, string secretKey, string region, string service, string sessionToken = "", DateTime? now = null)
    {
        var date = (now ?? DateTime.UtcNow).ToUniversalTime();
        var amzDate = date.ToString("yyyyMMdd'T'HHmmss'Z'", System.Globalization.CultureInfo.InvariantCulture);
        var day = amzDate[..8];
        var s3 = service.Equals("s3", StringComparison.OrdinalIgnoreCase);
        var payload = Hex(SHA256.HashData(r.Body ?? Array.Empty<byte>()));
        r.Headers.RemoveAll(h => h.Name.Equals("Authorization", StringComparison.OrdinalIgnoreCase) || h.Name.Equals("X-Amz-Date", StringComparison.OrdinalIgnoreCase)
            || h.Name.Equals("X-Amz-Security-Token", StringComparison.OrdinalIgnoreCase) || h.Name.Equals("X-Amz-Content-Sha256", StringComparison.OrdinalIgnoreCase));
        r.Headers.Add(new("X-Amz-Date", amzDate));
        if (sessionToken.Length > 0) r.Headers.Add(new("X-Amz-Security-Token", sessionToken));
        if (s3) r.Headers.Add(new("X-Amz-Content-Sha256", payload));

        var host = r.Url.IsDefaultPort ? r.Url.Host : $"{r.Url.Host}:{r.Url.Port}";
        var segments = System.Uri.UnescapeDataString(r.Url.AbsolutePath).Split('/');
        var path = string.Join("/", segments.Select(s => s3 ? Enc(s) : Enc(Enc(s))));
        if (path.Length == 0) path = "/";
        var query = string.Join("&", r.Url.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries)
            .Select(p => p.Split('=', 2)).Select(p => (k: Enc(System.Uri.UnescapeDataString(p[0])), v: Enc(p.Length > 1 ? System.Uri.UnescapeDataString(p[1]) : "")))
            .OrderBy(p => p.k, StringComparer.Ordinal).ThenBy(p => p.v, StringComparer.Ordinal).Select(p => p.k + "=" + p.v));
        var hs = new SortedDictionary<string, string>(StringComparer.Ordinal) { ["host"] = host };
        foreach (var h in r.Headers)
        {
            var n = h.Name.ToLowerInvariant();
            if (n != "content-type" && !n.StartsWith("x-amz-")) continue;
            var v = Regex.Replace(h.Value.Trim(), "\\s+", " ");
            hs[n] = hs.TryGetValue(n, out var old) ? old + "," + v : v;
        }
        var signed = string.Join(";", hs.Keys);
        var canonical = string.Join("\n", r.Method.ToUpperInvariant(), path, query, string.Concat(hs.Select(kv => kv.Key + ":" + kv.Value + "\n")), signed, payload);
        var scope = $"{day}/{region}/{service}/aws4_request";
        var toSign = string.Join("\n", "AWS4-HMAC-SHA256", amzDate, scope, Hex(SHA256.HashData(Encoding.UTF8.GetBytes(canonical))));
        byte[] Mac(byte[] key, string s) => HMACSHA256.HashData(key, Encoding.UTF8.GetBytes(s));
        var k = Mac(Encoding.UTF8.GetBytes("AWS4" + secretKey), day);
        k = Mac(k, region); k = Mac(k, service); k = Mac(k, "aws4_request");
        r.Headers.Add(new("Authorization", $"AWS4-HMAC-SHA256 Credential={accessKey}/{scope}, SignedHeaders={signed}, Signature={Hex(Mac(k, toSign))}"));
    }
}
