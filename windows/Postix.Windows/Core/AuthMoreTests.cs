using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Postix.Core;

/// JWT Bearer and NTLM — the same checks as the Mac's AuthTests.
public static partial class SelfTest
{
    static async Task AuthMoreTests()
    {
        JwtTests();
        await NtlmTests();
    }

    static void JwtTests()
    {
        // jwt.io's HS256 example, byte for byte (key order kept as written)
        var io = Jwt.Sign("HS256", "{\n  \"sub\": \"1234567890\",\n  \"name\": \"John Doe\",\n  \"iat\": 1516239022\n}", "your-256-bit-secret");
        Check(io == "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c",
            "jwt: HS256 matches the jwt.io example");
        string[] P(string t) => t.Split('.');
        JsonElement J(string seg) => JsonDocument.Parse(Jwt.Base64Any(seg)!).RootElement;

        foreach (var (alg, mac) in new (string, Func<byte[], byte[], byte[]>)[] { ("HS384", HMACSHA384.HashData), ("HS512", HMACSHA512.HashData) })
        {
            var t = P(Jwt.Sign(alg, "{\"a\":1}", "s3cr3t-key"));
            Check(t.Length == 3 && Jwt.B64Url(mac(Encoding.UTF8.GetBytes("s3cr3t-key"), Encoding.UTF8.GetBytes(t[0] + "." + t[1]))) == t[2], $"jwt: {alg} signature is HMAC of header.payload");
        }
        Check(Jwt.Sign("HS256", "{\"a\":1}", Convert.ToBase64String(Encoding.UTF8.GetBytes("raw-key-bytes")), true) == Jwt.Sign("HS256", "{\"a\":1}", "raw-key-bytes"), "jwt: Base64 secret is decoded");
        Check(Throws(() => Jwt.Sign("HS256", "{}", "%%%", true)), "jwt: bad Base64 secret is refused");

        var now = DateTimeOffset.FromUnixTimeSeconds(1_700_000_000);
        var t1 = P(Jwt.Sign("HS256", "{\"sub\":\"u1\"}", "k", header: "{\"kid\":\"key-7\",\"alg\":\"none\"}", addIat: true, now: now));
        Check(J(t1[1]).GetProperty("iat").GetInt64() == 1_700_000_000 && J(t1[1]).GetProperty("sub").GetString() == "u1", "jwt: iat added when missing");
        Check(J(t1[0]).GetProperty("kid").GetString() == "key-7" && J(t1[0]).GetProperty("alg").GetString() == "HS256" && J(t1[0]).GetProperty("typ").GetString() == "JWT",
            "jwt: extra header kept, alg can't be overridden");
        Check(J(P(Jwt.Sign("HS256", "{\"iat\":5}", "k", addIat: true, now: now))[1]).GetProperty("iat").GetInt64() == 5, "jwt: an iat in the payload is kept");
        Check(Throws(() => Jwt.Sign("HS256", "{oops", "k")) && Throws(() => Jwt.Sign("HS256", "[1]", "k")), "jwt: a payload that isn't a JSON object is refused");
        var ordered = P(Jwt.Sign("HS256", "{\"z\":1,\n \"a\": {\"y\": [1, 2]}}", "k"));
        Check(Encoding.UTF8.GetString(Jwt.Base64Any(ordered[1])!) == "{\"z\":1,\"a\":{\"y\":[1,2]}}", "jwt: payload key order and nesting kept, whitespace dropped");

        // RS / PS / ES: verified with the matching public key; PKCS#1, PKCS#8 and SEC1 PEM keys
        using var rsa = RSA.Create(2048);
        foreach (var (pem, kind) in new[] { (rsa.ExportRSAPrivateKeyPem(), "PKCS#1"), (rsa.ExportPkcs8PrivateKeyPem(), "PKCS#8") })
            foreach (var alg in new[] { "RS256", "RS384", "RS512", "PS256", "PS384", "PS512" })
            {
                var t = P(Jwt.Sign(alg, "{\"sub\":\"r\"}", privateKeyPem: pem));
                var hash = alg[2..] switch { "256" => HashAlgorithmName.SHA256, "384" => HashAlgorithmName.SHA384, _ => HashAlgorithmName.SHA512 };
                var ok = rsa.VerifyData(Encoding.ASCII.GetBytes(t[0] + "." + t[1]), Jwt.Base64Any(t[2])!, hash, alg.StartsWith("PS") ? RSASignaturePadding.Pss : RSASignaturePadding.Pkcs1);
                if (!ok || alg == "RS256" || alg == "PS512") Check(ok, $"jwt: {alg} verifies with the public key ({kind})");
            }
        using var other = RSA.Create(2048);
        var rs = P(Jwt.Sign("RS256", "{}", privateKeyPem: rsa.ExportPkcs8PrivateKeyPem()));
        Check(!other.VerifyData(Encoding.ASCII.GetBytes(rs[0] + "." + rs[1]), Jwt.Base64Any(rs[2])!, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1), "jwt: a wrong key doesn't verify");
        foreach (var (alg, curve, hash) in new[] { ("ES256", ECCurve.NamedCurves.nistP256, HashAlgorithmName.SHA256), ("ES384", ECCurve.NamedCurves.nistP384, HashAlgorithmName.SHA384) })
        {
            using var ec = ECDsa.Create(curve);
            foreach (var pem in new[] { ec.ExportECPrivateKeyPem(), ec.ExportPkcs8PrivateKeyPem() })
            {
                var t = P(Jwt.Sign(alg, "{\"sub\":\"e\"}", privateKeyPem: pem));
                var sig = Jwt.Base64Any(t[2])!;
                Check(sig.Length == (alg == "ES256" ? 64 : 96) && ec.VerifyData(Encoding.ASCII.GetBytes(t[0] + "." + t[1]), sig, hash, DSASignatureFormat.IeeeP1363FixedFieldConcatenation),
                    $"jwt: {alg} verifies, raw r‖s signature ({(pem.Contains("EC PRIVATE") ? "SEC1" : "PKCS#8")})");
            }
        }
        using var p256 = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        Check(Throws(() => Jwt.Sign("ES384", "{}", privateKeyPem: p256.ExportECPrivateKeyPem())), "jwt: ES384 with a P-256 key is refused");
        Check(Throws(() => Jwt.Sign("RS256", "{}", privateKeyPem: "not a key")) && Throws(() => Jwt.Sign("RS256", "{}", privateKeyPem: p256.ExportECPrivateKeyPem())),
            "jwt: a missing or wrong-kind key is explained");

        // On Send: header with prefix or query param; Postman round trip; codegen
        var a = new Auth { Type = AuthType.jwt, JwtSecret = "{{jwtKey}}", JwtPayload = "{\"user\":\"{{who}}\"}", JwtAddIat = false };
        var filled = Jwt.Token(a, s => s.Replace("{{jwtKey}}", "k").Replace("{{who}}", "ann"));
        Check(filled == Jwt.Sign("HS256", "{\"user\":\"ann\"}", "k"), "jwt: {{variables}} filled before signing");
        var spec = new RequestSpec { Url = "https://api.test/x", Auth = a };
        var back = Postman.Import(Postman.ExportCollection(new RequestCollection { Name = "J", Items = { Node.Request("r", spec) } })).Collection!;
        var ba = back.Items[0].Spec!.Auth;
        Check(ba.Type == AuthType.jwt && ba.JwtSecret == "{{jwtKey}}" && ba.JwtPayload == a.JwtPayload && ba.JwtInHeader && ba.JwtHeaderPrefix == "Bearer", "jwt: Postman round trip");
        var code = CodeGen.Code(new CodeRequest(spec, s => s.Replace("{{jwtKey}}", "k").Replace("{{who}}", "ann")), SnippetLanguage.curl);
        Check(code.Contains("Bearer " + filled), "jwt: generated code carries the signed token when values are filled");
        Check(CodeGen.Code(new CodeRequest(spec, s => s), SnippetLanguage.curl).Contains("<JWT signed on send>"), "jwt: generated code shows a placeholder when values are missing");
    }


    static async Task NtlmTests()
    {
        static string Hex(byte[] d) => Convert.ToHexString(d).ToLowerInvariant();
        Check(Hex(Md4.Hash([])) == "31d6cfe0d16ae931b73c59d7e0c089c0" && Hex(Md4.Hash("abc"u8.ToArray())) == "a448017aaf21d8525fc10ae87aa6729d"
              && Hex(Md4.Hash("message digest"u8.ToArray())) == "d9130a8164549fe818874806e1c7014b", "ntlm: MD4 test vectors (RFC 1320)");
        Check(Hex(Ntlm.NtHash("Password")) == "a4f49c406510bdcab6824ee7c30fd852", "ntlm: NT hash (MS-NLMP 4.2.2.1.2)");
        Check(Hex(Ntlm.NtowfV2("Password", "User", "Domain")) == "0c868a403bfd7a93a3001ef22ef02e3f", "ntlm: NTOWFv2 (MS-NLMP 4.2.4.1.1)");

        var rt = new RequestSpec { Url = "https://x.test", Auth = new Auth { Type = AuthType.ntlm, Username = "alice", Password = "pw", NtlmDomain = "CORP" } };
        var back = Postman.Import(Postman.ExportCollection(new RequestCollection { Name = "N", Items = { Node.Request("r", rt) } })).Collection!.Items[0].Spec!.Auth;
        Check(back.Type == AuthType.ntlm && back.Username == "alice" && back.NtlmDomain == "CORP", "ntlm: Postman round trip");
        Check(Curl.Export(rt).Contains("--ntlm -u 'CORP\\alice:pw'"), "ntlm: copy as cURL: " + Curl.Export(rt).Replace("\n", " "));

        // A real handshake against a local NTLMv2 server, through the app's send path
        var keep = Ntlm.UsePlatform;
        Ntlm.UsePlatform = false;
        using var server = new NtlmTestServer("alice", "Pa$$w0rd!", "CORP");
        async Task<Execution> Run(string? password, string domain = "CORP")
        {
            var spec = new RequestSpec { Url = $"http://127.0.0.1:{server.Port}/hello" };
            if (password != null) spec.Auth = new Auth { Type = AuthType.ntlm, Username = "{{user}}", Password = password, NtlmDomain = domain };
            var store = new VariableStore(new() { ["user"] = "alice" }, new(), new());
            return await RequestRunner.Run(new RunInput { Spec = spec }, store, default);
        }
        var ok = await Run("Pa$$w0rd!");
        Check(ok.Response?.Status == 200 && ok.Response.Text == "hello CORP\\alice", $"ntlm: NTLMv2 handshake → 200: {ok.Response?.Status} {ok.Error} log: {string.Join(" | ", server.Events)}");
        Check(server.SameConnection, "ntlm: all three legs on one connection");
        Check(server.LastWasV2, "ntlm: the response was NTLMv2");
        var wrong = await Run("nope");
        Check(wrong.Response?.Status == 401, $"ntlm: wrong password → the server's 401 is shown ({wrong.Response?.Status}, {wrong.Error ?? "no error"})");
        var none = await Run(null);
        Check(none.Response?.Status == 401, "ntlm: no NTLM auth set → 401, nothing sent for us");
        Ntlm.UsePlatform = keep;
    }

    /// HTTP/1.1 on 127.0.0.1 that wants NTLM: 401 → Type 1 → 401 with a Type 2 challenge → Type 3, checked as NTLMv2.
    sealed class NtlmTestServer : IDisposable
    {
        readonly TcpListener listener = new(IPAddress.Loopback, 0);
        readonly string user, password, domain;
        public int Port { get; }
        public List<string> Events { get; } = new();
        public bool SameConnection { get; private set; }
        public bool LastWasV2 { get; private set; }

        public NtlmTestServer(string user, string password, string domain)
        {
            this.user = user; this.password = password; this.domain = domain;
            listener.Start();
            Port = ((IPEndPoint)listener.LocalEndpoint).Port;
            _ = Task.Run(Accept);
        }

        async Task Accept()
        {
            var conn = 0;
            while (true)
            {
                TcpClient c;
                try { c = await listener.AcceptTcpClientAsync(); } catch { return; }
                var id = Interlocked.Increment(ref conn);
                _ = Task.Run(() => Serve(c, id));
            }
        }

        async Task Serve(TcpClient c, int id)
        {
            using var _c = c;
            var s = c.GetStream();
            var reader = new StreamReader(s, Encoding.ASCII);
            byte[]? challenge = null;
            async Task Send(string status, params string[] headers)
            {
                var body = status.StartsWith("200") ? "" : "denied";
                var text = $"HTTP/1.1 {status}\r\n" + string.Concat(headers.Select(h => h + "\r\n")) + $"Content-Length: {Encoding.UTF8.GetByteCount(body)}\r\n\r\n";
                await s.WriteAsync(Encoding.ASCII.GetBytes(text));
                await s.WriteAsync(Encoding.UTF8.GetBytes(body));
            }
            while (true)
            {
                string? line;
                try { line = await reader.ReadLineAsync(); } catch { return; }
                if (line == null) return;
                if (line.Length == 0) continue;
                string auth = "";
                int len = 0;
                while ((line = await reader.ReadLineAsync()) is { Length: > 0 })
                {
                    if (line.StartsWith("Authorization:", StringComparison.OrdinalIgnoreCase)) auth = line[14..].Trim();
                    if (line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase)) len = int.Parse(line[15..].Trim());
                }
                if (len > 0) { var buf = new char[len]; await reader.ReadBlockAsync(buf, 0, len); }
                lock (Events) Events.Add($"c{id}:" + (auth.Length == 0 ? "none" : auth[..Math.Min(8, auth.Length)]));
                byte[]? token = null;
                foreach (var p in new[] { "NTLM ", "Negotiate " })
                    if (auth.StartsWith(p, StringComparison.OrdinalIgnoreCase)) try { token = Convert.FromBase64String(auth[p.Length..]); } catch { }
                if (token == null || Ntlm.MessageType(token) is not uint type) { await Send("401 Unauthorized", "WWW-Authenticate: NTLM"); continue; }
                if (type == 1)
                {
                    challenge = RandomNumberGenerator.GetBytes(8);
                    await Send("401 Unauthorized", "WWW-Authenticate: NTLM " + Convert.ToBase64String(Ntlm.ChallengeMessage(challenge, domain, "SERVER")));
                }
                else if (type == 3 && challenge != null && Ntlm.ParseAuthenticate(token) is { } a)
                {
                    var ok = a.User.Equals(user, StringComparison.OrdinalIgnoreCase) && Ntlm.Verify(a, password, challenge);
                    LastWasV2 = a.Nt.Length > 24;
                    if (ok)
                    {
                        SameConnection = true;
                        var body = $"hello {a.Domain}\\{a.User}";
                        await s.WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 200 OK\r\nContent-Length: {Encoding.UTF8.GetByteCount(body)}\r\n\r\n"));
                        await s.WriteAsync(Encoding.UTF8.GetBytes(body));
                    }
                    else await Send("401 Unauthorized", "WWW-Authenticate: NTLM");
                }
                else
                {
                    // A Type 3 on a connection that never got our challenge: NTLM was split over connections.
                    lock (Events) Events.Add($"c{id}:type3-without-challenge");
                    await Send("401 Unauthorized", "WWW-Authenticate: NTLM");
                }
            }
        }

        public void Dispose() { try { listener.Stop(); } catch { } }
    }
}
