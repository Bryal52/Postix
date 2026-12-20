using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;

namespace Postix.Core;

/// A collection or environment locked with a password, to send to someone or keep as a backup.
/// The same format as the Mac version: a header line, then base64 of salt(16) · iterations(4, big-endian) ·
/// AES-256-GCM nonce(12) · ciphertext · tag(16); the key comes from the password with PBKDF2-HMAC-SHA256.
public static class PasswordFile
{
    public const string Header = "POSTIX-ENCRYPTED-1";
    public const int Iterations = 600_000;
    public const int MinimumPasswordLength = 8;

    public sealed class Failure(string message) : Exception(message);
    public static string ShortPassword => $"The password needs at least {MinimumPasswordLength} characters";
    public const string WrongPassword = "Wrong password, or the file was changed";
    public const string Damaged = "This isn't a Postix password file, or it's damaged";

    public static bool IsLocked(string text) => text.TrimStart().StartsWith(Header, StringComparison.Ordinal);
    public static bool IsLocked(byte[] data) => IsLocked(Encoding.UTF8.GetString(data, 0, Math.Min(data.Length, 80)));

    public static string Lock(byte[] plain, string password, int iterations = Iterations)
    {
        if (password.Length < MinimumPasswordLength) throw new Failure(ShortPassword);
        var salt = RandomNumberGenerator.GetBytes(16);
        var nonce = RandomNumberGenerator.GetBytes(12);
        var key = Rfc2898DeriveBytes.Pbkdf2(Encoding.UTF8.GetBytes(password), salt, iterations, HashAlgorithmName.SHA256, 32);
        var cipher = new byte[plain.Length];
        var tag = new byte[16];
        using (var aes = new AesGcm(key, 16)) aes.Encrypt(nonce, plain, cipher, tag);
        var iter = new byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(iter, (uint)iterations);
        var b64 = Convert.ToBase64String([.. salt, .. iter, .. nonce, .. cipher, .. tag]);
        var sb = new StringBuilder(Header).Append('\n');
        for (int i = 0; i < b64.Length; i += 76) sb.Append(b64, i, Math.Min(76, b64.Length - i)).Append('\n');
        return sb.ToString();
    }

    public static byte[] Unlock(string text, string password)
    {
        var t = text.Trim();
        if (!t.StartsWith(Header, StringComparison.Ordinal)) throw new Failure(Damaged);
        byte[] all;
        try { all = Convert.FromBase64String(new string(t[Header.Length..].Where(c => !char.IsWhiteSpace(c)).ToArray())); }
        catch { throw new Failure(Damaged); }
        if (all.Length < 16 + 4 + 12 + 16) throw new Failure(Damaged);
        var iterations = BinaryPrimitives.ReadUInt32BigEndian(all.AsSpan(16, 4));
        if (iterations < 10_000 || iterations > 10_000_000) throw new Failure(Damaged);
        var key = Rfc2898DeriveBytes.Pbkdf2(Encoding.UTF8.GetBytes(password), all.AsSpan(0, 16).ToArray(), (int)iterations, HashAlgorithmName.SHA256, 32);
        var body = all.AsSpan(20);
        var plain = new byte[body.Length - 28];
        try
        {
            using var aes = new AesGcm(key, 16);
            aes.Decrypt(body[..12], body.Slice(12, plain.Length), body.Slice(12 + plain.Length, 16), plain);
        }
        catch (CryptographicException) { throw new Failure(WrongPassword); }
        return plain;
    }

    public static string LockedFileName(string name) => (name.EndsWith(".json", StringComparison.OrdinalIgnoreCase) ? name[..^5] : name) + ".postix";
}
