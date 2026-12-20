using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Postix.Core;

/// JWS algorithms Postix can sign with (Postman's "JWT Bearer" list).
public static class JwtAlgorithms
{
    public static readonly string[] All = ["HS256", "HS384", "HS512", "RS256", "RS384", "RS512", "PS256", "PS384", "PS512", "ES256", "ES384"];
    /// HMAC with a shared secret; the others sign with a private key.
    public static bool UsesSecret(string a) => a.StartsWith("HS", StringComparison.Ordinal);
}

public sealed class JwtException(string message) : Exception(message);

/// Builds and signs a compact JWS: base64url(header).base64url(payload).base64url(signature). Same rules as the Mac.
public static class Jwt
{
    /// payload, header: JSON objects as text, {{variables}} already filled. Key order is kept as written.
    public static string Sign(string algorithm, string payload, string secret = "", bool secretIsBase64 = false, string privateKeyPem = "",
                              string header = "{}", bool addIat = false, DateTimeOffset? now = null)
    {
        if (!JwtAlgorithms.All.Contains(algorithm)) throw new JwtException($"JWT could not be signed: unknown algorithm {algorithm}");
        var body = Compact(payload.Trim().Length == 0 ? "{}" : payload, m => new JwtException("JWT payload is not a JSON object: " + m));
        if (addIat && !HasKey(body, "iat")) body = Insert(body, "iat", (now ?? DateTimeOffset.UtcNow).ToUnixTimeSeconds().ToString());
        var head = "{\"alg\":\"" + algorithm + "\",\"typ\":\"JWT\"}";
        var extra = Compact(header.Trim().Length == 0 ? "{}" : header, m => new JwtException("JWT header is not a JSON object: " + m));
        if (extra != "{}")
        {
            // Fields from the extra header win over typ; alg always matches the signature.
            head = extra;
            if (!HasKey(head, "typ")) head = Insert(head, "typ", "\"JWT\"", first: true);
            head = HasKey(head, "alg") ? Replace(head, "alg", "\"" + algorithm + "\"") : Insert(head, "alg", "\"" + algorithm + "\"", first: true);
        }
        var input = B64Url(Encoding.UTF8.GetBytes(head)) + "." + B64Url(Encoding.UTF8.GetBytes(body));
        return input + "." + B64Url(Signature(Encoding.UTF8.GetBytes(input), algorithm, secret, secretIsBase64, privateKeyPem));
    }

    /// The token for a request: the auth's fields with {{variables}} filled by `fill`.
    public static string Token(Auth a, Func<string, string> fill, DateTimeOffset? now = null) =>
        Sign(a.JwtAlgorithm, fill(a.JwtPayload), fill(a.JwtSecret), a.JwtSecretBase64, fill(a.JwtPrivateKey), fill(a.JwtHeader), a.JwtAddIat, now);

    static byte[] Signature(byte[] data, string a, string secret, bool secretIsBase64, string pem)
    {
        if (JwtAlgorithms.UsesSecret(a))
        {
            byte[] key;
            if (secretIsBase64) key = Base64Any(secret) ?? throw new JwtException("JWT secret is not valid Base64");
            else key = Encoding.UTF8.GetBytes(secret);
            return a switch { "HS256" => HMACSHA256.HashData(key, data), "HS384" => HMACSHA384.HashData(key, data), _ => HMACSHA512.HashData(key, data) };
        }
        var label = PemLabel(pem) ?? throw new JwtException("JWT private key can't be used: paste the key in PEM (-----BEGIN … PRIVATE KEY-----)");
        if (label == "ENCRYPTED PRIVATE KEY") throw new JwtException("JWT private key can't be used: the key is encrypted; export it without a password");
        var hash = a[2..] switch { "256" => HashAlgorithmName.SHA256, "384" => HashAlgorithmName.SHA384, _ => HashAlgorithmName.SHA512 };
        if (a.StartsWith("ES"))
        {
            using var ec = ECDsa.Create();
            try { ec.ImportFromPem(pem); }
            catch (Exception e) { throw new JwtException($"JWT private key can't be used: {a} needs a {(a == "ES256" ? "P-256" : "P-384")} EC private key in PEM ({e.Message})"); }
            var want = a == "ES256" ? 256 : 384;
            if (ec.KeySize != want) throw new JwtException($"JWT private key can't be used: {a} needs a P-{want} key, this one is P-{ec.KeySize}");
            return ec.SignData(data, hash, DSASignatureFormat.IeeeP1363FixedFieldConcatenation);
        }
        if (label != "RSA PRIVATE KEY" && label != "PRIVATE KEY") throw new JwtException($"JWT private key can't be used: RS/PS algorithms need an RSA private key, got \"{label}\"");
        using var rsa = RSA.Create();
        try { rsa.ImportFromPem(pem); }
        catch (Exception e) { throw new JwtException("JWT private key can't be used: " + e.Message); }
        return rsa.SignData(data, hash, a.StartsWith("PS") ? RSASignaturePadding.Pss : RSASignaturePadding.Pkcs1);
    }

    static string? PemLabel(string pem)
    {
        var m = System.Text.RegularExpressions.Regex.Match(pem, "-----BEGIN ([A-Z0-9 ]+)-----");
        return m.Success ? m.Groups[1].Value : null;
    }

    // JSON text kept in the user's key order

    /// Checks `text` is a JSON object and drops the whitespace between tokens.
    public static string Compact(string text, Func<string, Exception> error)
    {
        try
        {
            using var doc = JsonDocument.Parse(text);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) throw error("not an object");
        }
        catch (JsonException e) { throw error(e.Message); }
        var sb = new StringBuilder(text.Length);
        bool inString = false, escaped = false;
        foreach (var ch in text)
        {
            if (inString)
            {
                sb.Append(ch);
                if (escaped) escaped = false; else if (ch == '\\') escaped = true; else if (ch == '"') inString = false;
            }
            else if (ch == '"') { inString = true; sb.Append(ch); }
            else if (!char.IsWhiteSpace(ch)) sb.Append(ch);
        }
        return sb.ToString();
    }

    public static bool HasKey(string compact, string key) => TopLevelKey(compact, key) != null;

    static string Insert(string compact, string key, string raw, bool first = false)
    {
        var pair = "\"" + key + "\":" + raw;
        if (compact == "{}") return "{" + pair + "}";
        return first ? "{" + pair + "," + compact[1..] : compact[..^1] + "," + pair + "}";
    }

    static string Replace(string compact, string key, string raw)
    {
        if (TopLevelKey(compact, key) is not (int a, int b)) return compact;
        return compact[..a] + "\"" + key + "\":" + raw + compact[b..];
    }

    /// The span of `"key":value` at depth 1.
    static (int, int)? TopLevelKey(string s, string key)
    {
        int depth = 0, i = 0;
        var expectKey = false;
        while (i < s.Length)
        {
            var c = s[i];
            if (c == '"')
            {
                var start = i;
                int j = i + 1; var esc = false;
                while (j < s.Length) { if (esc) esc = false; else if (s[j] == '\\') esc = true; else if (s[j] == '"') break; j++; }
                var text = s[(i + 1)..Math.Min(j, s.Length)];
                i = j + 1;
                if (depth == 1 && expectKey && i < s.Length && s[i] == ':')
                {
                    expectKey = false;
                    if (text == key)
                    {
                        int k = i + 1, d = 0; bool inStr = false, e2 = false;
                        while (k < s.Length)
                        {
                            var ch = s[k];
                            if (inStr) { if (e2) e2 = false; else if (ch == '\\') e2 = true; else if (ch == '"') inStr = false; }
                            else if (ch == '"') inStr = true;
                            else if (ch is '{' or '[') d++;
                            else if (ch is '}' or ']') { if (d == 0) break; d--; }
                            else if (ch == ',' && d == 0) break;
                            k++;
                        }
                        return (start, k);
                    }
                }
                continue;
            }
            if (c is '{' or '[') { depth++; if (depth == 1 && c == '{') expectKey = true; }
            else if (c is '}' or ']') depth--;
            else if (c == ',' && depth == 1) expectKey = true;
            i++;
        }
        return null;
    }

    public static string B64Url(byte[] d) => Convert.ToBase64String(d).Replace('+', '-').Replace('/', '_').TrimEnd('=');

    /// Standard or URL-safe Base64, padding optional.
    public static byte[]? Base64Any(string s)
    {
        var t = s.Trim().Replace('-', '+').Replace('_', '/');
        while (t.Length % 4 != 0) t += "=";
        try { return Convert.FromBase64String(t); } catch { return null; }
    }
}
