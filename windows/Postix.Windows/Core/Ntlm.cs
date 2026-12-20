using System.Net;
using System.Security.Cryptography;
using System.Text;

namespace Postix.Core;

/// NTLM (MS-NLMP): the NT hash, NTOWFv2 and NTLMv2 responses, and the three messages.
/// The handshake runs over one connection (NTLM authenticates the TCP connection, not the request).
public static class Ntlm
{
    /// On Windows the system's NTLM (SSPI) answers the challenge; elsewhere — and in tests — Postix's own NTLMv2.
    public static bool UsePlatform = OperatingSystem.IsWindows();

    public static byte[] Utf16(string s) => Encoding.Unicode.GetBytes(s);

    /// NTOWFv1 = MD4(UTF-16LE(password)).
    public static byte[] NtHash(string password) => Md4.Hash(Utf16(password));

    /// NTOWFv2 = HMAC-MD5(NT hash, UTF-16LE(uppercase(user) + domain)).
    public static byte[] NtowfV2(string password, string user, string domain) =>
        HMACMD5.HashData(NtHash(password), Utf16(user.ToUpperInvariant() + domain));

    /// NTProofStr = HMAC-MD5(NTOWFv2, serverChallenge ‖ temp), where temp is the NTLMv2 blob.
    public static byte[] NtProof(byte[] key, byte[] serverChallenge, byte[] temp) => HMACMD5.HashData(key, (byte[])[.. serverChallenge, .. temp]);

    public static readonly byte[] Signature = "NTLMSSP\0"u8.ToArray();

    const uint Unicode = 0x1, RequestTarget = 0x4, NtlmFlag = 0x200, AlwaysSign = 0x8000, ExtendedSecurity = 0x80000,
        TargetInfo = 0x800000, Version = 0x2000000, F128 = 0x20000000, F56 = 0x80000000;

    /// Type 1 (NEGOTIATE).
    public static byte[] Negotiate()
    {
        var flags = Unicode | RequestTarget | NtlmFlag | AlwaysSign | ExtendedSecurity | F128 | F56;
        return [.. Signature, .. Le32(1), .. Le32(flags), .. new byte[16]];
    }

    public sealed record Challenge(byte[] ServerChallenge, byte[] TargetInfo, uint Flags);

    public static uint? MessageType(byte[] m) => m.Length >= 12 && m.AsSpan(0, 8).SequenceEqual(Signature) ? U32(m, 8) : null;

    public static Challenge? ParseChallenge(byte[] m)
    {
        if (MessageType(m) != 2 || m.Length < 48) return null;
        var flags = U32(m, 20);
        var ch = m[24..32];
        byte[] info = [];
        if (m.Length >= 48)
        {
            int len = U16(m, 40), off = (int)U32(m, 44);
            if (len > 0 && off + len <= m.Length) info = m[off..(off + len)];
        }
        return new(ch, info, flags);
    }

    /// Type 3 (AUTHENTICATE) with an NTLMv2 response. `clientChallenge` and `now` only for tests.
    public static byte[] Authenticate(Challenge c, string user, string password, string domain, string workstation,
                                      byte[]? clientChallenge = null, DateTimeOffset? now = null)
    {
        var key = NtowfV2(password, user, domain);
        var cc = clientChallenge ?? RandomNumberGenerator.GetBytes(8);
        // The server's timestamp when it sent one (MsvAvTimestamp), else ours.
        var ts = AvTimestamp(c.TargetInfo) ?? Le64(FileTime(now ?? DateTimeOffset.UtcNow));
        byte[] temp = [1, 1, 0, 0, 0, 0, 0, 0, .. ts, .. cc, 0, 0, 0, 0, .. c.TargetInfo, 0, 0, 0, 0];
        var proof = NtProof(key, c.ServerChallenge, temp);
        byte[] nt = [.. proof, .. temp];
        // With a server timestamp the LMv2 response is zeros (MS-NLMP 3.1.5.1.2).
        byte[] lm = AvTimestamp(c.TargetInfo) != null ? new byte[24] : [.. HMACMD5.HashData(key, (byte[])[.. c.ServerChallenge, .. cc]), .. cc];
        var d = Utf16(domain); var u = Utf16(user); var w = Utf16(workstation);
        var flags = Unicode | RequestTarget | NtlmFlag | AlwaysSign | ExtendedSecurity | TargetInfo | F128 | F56;
        const int header = 64;
        var off = header;
        var m = new List<byte>(Signature); m.AddRange(Le32(3));
        void Field(byte[] data) { m.AddRange(Le16((ushort)data.Length)); m.AddRange(Le16((ushort)data.Length)); m.AddRange(Le32((uint)off)); off += data.Length; }
        Field(lm); Field(nt); Field(d); Field(u); Field(w); Field([]);   // last: no session key
        m.AddRange(Le32(flags));
        m.AddRange(lm); m.AddRange(nt); m.AddRange(d); m.AddRange(u); m.AddRange(w);
        return [.. m];
    }

    static byte[]? AvTimestamp(byte[] info)
    {
        var i = 0;
        while (i + 4 <= info.Length)
        {
            var id = U16(info, i); var len = U16(info, i + 2);
            if (id == 0) break;
            if (id == 7 && len == 8 && i + 12 <= info.Length) return info[(i + 4)..(i + 12)];
            i += 4 + len;
        }
        return null;
    }

    // The server side, for the test server

    public static byte[] ChallengeMessage(byte[] serverChallenge, string targetName, string computer, DateTimeOffset? timestamp = null)
    {
        var target = Utf16(targetName);
        var info = new List<byte>();
        void Av(ushort id, byte[] v) { info.AddRange(Le16(id)); info.AddRange(Le16((ushort)v.Length)); info.AddRange(v); }
        Av(2, Utf16(targetName)); Av(1, Utf16(computer));
        Av(4, Utf16(targetName.ToLowerInvariant() + ".test")); Av(3, Utf16(computer.ToLowerInvariant() + "." + targetName.ToLowerInvariant() + ".test"));
        Av(7, Le64(FileTime(timestamp ?? DateTimeOffset.UtcNow))); Av(0, []);
        uint flags = 0x1 | 0x4 | 0x200 | 0x8000 | 0x10000 | 0x80000 | 0x800000 | 0x2000000 | 0x20000000 | 0x80000000;
        const int headerLen = 56;
        var m = new List<byte>(Signature); m.AddRange(Le32(2));
        m.AddRange(Le16((ushort)target.Length)); m.AddRange(Le16((ushort)target.Length)); m.AddRange(Le32(headerLen));
        m.AddRange(Le32(flags)); m.AddRange(serverChallenge); m.AddRange(new byte[8]);
        m.AddRange(Le16((ushort)info.Count)); m.AddRange(Le16((ushort)info.Count)); m.AddRange(Le32((uint)(headerLen + target.Length)));
        m.AddRange(new byte[] { 10, 0, 0x61, 0x4a, 0, 0, 0, 15 });
        m.AddRange(target); m.AddRange(info);
        return [.. m];
    }

    public sealed record AuthenticateParts(byte[] Lm, byte[] Nt, string Domain, string User, string Workstation);

    public static AuthenticateParts? ParseAuthenticate(byte[] m)
    {
        if (MessageType(m) != 3 || m.Length < 64) return null;
        byte[]? F(int at) { int len = U16(m, at), off = (int)U32(m, at + 4); return off + len <= m.Length ? m[off..(off + len)] : null; }
        var uni = (U32(m, 60) & 1) != 0;
        string T(byte[]? d) => d == null ? "" : uni ? Encoding.Unicode.GetString(d) : Encoding.UTF8.GetString(d);
        if (F(12) is not { } lm || F(20) is not { } nt) return null;
        return new(lm, nt, T(F(28)), T(F(36)), T(F(44)));
    }

    /// True when a Type 3 NTLMv2 response was made with `password` for this server challenge.
    public static bool Verify(AuthenticateParts a, string password, byte[] serverChallenge)
    {
        if (a.Nt.Length <= 16) return false;   // NTLMv1 (24 bytes): not accepted
        var key = NtowfV2(password, a.User, a.Domain);
        return NtProof(key, serverChallenge, a.Nt[16..]).AsSpan().SequenceEqual(a.Nt.AsSpan(0, 16));
    }

    // The handshake over HTTP

    /// Sends `req` answering an NTLM challenge with `user`/`password` on one connection: Type 1 → 401 + Type 2 → Type 3.
    /// A request that isn't challenged is answered as is; a wrong password shows the server's 401.
    public static async Task<HttpResult> Send(ResolvedRequest req, string user, string password, string domain, string workstation, CancellationToken cancel)
    {
        using var client = Http.DedicatedClient(req.VerifySsl, req.Url,
            UsePlatform ? new NetworkCredential(user, password, domain) : null);
        if (UsePlatform) return await Http.Send(req, cancel, client);
        var first = Copy(req);
        first.Headers.RemoveAll(h => h.Name.Equals("Authorization", StringComparison.OrdinalIgnoreCase));
        first.Headers.Add(new("Authorization", "NTLM " + Convert.ToBase64String(Negotiate())));
        var r1 = await Http.Send(first, cancel, client);
        if (r1.Status != 401) return r1;
        var challenge = r1.Headers.Where(h => h.Name.Equals("WWW-Authenticate", StringComparison.OrdinalIgnoreCase))
            .Select(h => h.Value.Trim()).FirstOrDefault(v => v.StartsWith("NTLM ", StringComparison.OrdinalIgnoreCase) || v.StartsWith("Negotiate ", StringComparison.OrdinalIgnoreCase));
        if (challenge == null) return r1;
        byte[] token;
        try { token = Convert.FromBase64String(challenge[(challenge.IndexOf(' ') + 1)..].Trim()); } catch { return r1; }
        if (ParseChallenge(token) is not { } c) return r1;
        var third = Copy(req);
        third.Headers.RemoveAll(h => h.Name.Equals("Authorization", StringComparison.OrdinalIgnoreCase));
        var workstationName = workstation.Length > 0 ? workstation : "POSTIX";
        third.Headers.Add(new("Authorization", "NTLM " + Convert.ToBase64String(Authenticate(c, user, password, domain, workstationName))));
        return await Http.Send(third, cancel, client);
    }

    static ResolvedRequest Copy(ResolvedRequest r) => new()
    {
        Method = r.Method, Url = r.Url, Body = r.Body, VerifySsl = r.VerifySsl, FollowRedirects = r.FollowRedirects, TimeoutMs = r.TimeoutMs,
        Headers = r.Headers.Select(h => new Header(h.Name, h.Value)).ToList(),
    };

    // Little-endian helpers

    static byte[] Le16(ushort v) => [(byte)v, (byte)(v >> 8)];
    static byte[] Le32(uint v) => [(byte)v, (byte)(v >> 8), (byte)(v >> 16), (byte)(v >> 24)];
    static byte[] Le64(ulong v) => [.. Le32((uint)v), .. Le32((uint)(v >> 32))];
    static ushort U16(byte[] d, int at) => (ushort)(d[at] | d[at + 1] << 8);
    static uint U32(byte[] d, int at) => (uint)(d[at] | d[at + 1] << 8 | d[at + 2] << 16 | d[at + 3] << 24);
    /// 100-ns ticks since 1601-01-01.
    static ulong FileTime(DateTimeOffset t) => (ulong)t.ToFileTime();
}

/// MD4 (RFC 1320): only for the NT hash, which is defined on it (.NET has no MD4).
public static class Md4
{
    public static byte[] Hash(byte[] message)
    {
        uint a0 = 0x67452301, b0 = 0xefcdab89, c0 = 0x98badcfe, d0 = 0x10325476;
        var m = new List<byte>(message) { 0x80 };
        while (m.Count % 64 != 56) m.Add(0);
        var bitLen = (ulong)message.Length * 8;
        for (int i = 0; i < 8; i++) m.Add((byte)(bitLen >> (8 * i)));
        static uint R(uint x, int n) => (x << n) | (x >> (32 - n));
        var x = new uint[16];
        for (int chunk = 0; chunk < m.Count; chunk += 64)
        {
            for (int i = 0; i < 16; i++) { var j = chunk + i * 4; x[i] = (uint)(m[j] | m[j + 1] << 8 | m[j + 2] << 16 | m[j + 3] << 24); }
            uint a = a0, b = b0, c = c0, d = d0;
            static uint F(uint x, uint y, uint z) => (x & y) | (~x & z);
            static uint G(uint x, uint y, uint z) => (x & y) | (x & z) | (y & z);
            static uint H(uint x, uint y, uint z) => x ^ y ^ z;
            foreach (var i in new[] { 0, 4, 8, 12 })
            {
                a = R(a + F(b, c, d) + x[i], 3); d = R(d + F(a, b, c) + x[i + 1], 7);
                c = R(c + F(d, a, b) + x[i + 2], 11); b = R(b + F(c, d, a) + x[i + 3], 19);
            }
            foreach (var i in new[] { 0, 1, 2, 3 })
            {
                a = R(a + G(b, c, d) + x[i] + 0x5a827999, 3); d = R(d + G(a, b, c) + x[i + 4] + 0x5a827999, 5);
                c = R(c + G(d, a, b) + x[i + 8] + 0x5a827999, 9); b = R(b + G(c, d, a) + x[i + 12] + 0x5a827999, 13);
            }
            foreach (var i in new[] { 0, 2, 1, 3 })
            {
                a = R(a + H(b, c, d) + x[i] + 0x6ed9eba1, 3); d = R(d + H(a, b, c) + x[i + 8] + 0x6ed9eba1, 9);
                c = R(c + H(d, a, b) + x[i + 4] + 0x6ed9eba1, 11); b = R(b + H(c, d, a) + x[i + 12] + 0x6ed9eba1, 15);
            }
            a0 += a; b0 += b; c0 += c; d0 += d;
        }
        var outp = new byte[16];
        BitConverter.TryWriteBytes(outp.AsSpan(0), a0); BitConverter.TryWriteBytes(outp.AsSpan(4), b0);
        BitConverter.TryWriteBytes(outp.AsSpan(8), c0); BitConverter.TryWriteBytes(outp.AsSpan(12), d0);
        return outp;
    }
}
