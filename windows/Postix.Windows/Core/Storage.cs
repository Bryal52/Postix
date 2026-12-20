using System.Security.Cryptography;
using System.Text;

namespace Postix.Core;

/// Encrypts small files for the current Windows user (DPAPI): another account or another PC can't read them.
/// Elsewhere (developer builds on a Mac) AES-GCM with a key file next to the data, readable only by its owner.
public interface ISecretBox
{
    byte[] Protect(byte[] plain);
    /// null when it can't be decrypted (another user, another PC, a damaged file).
    byte[]? Unprotect(byte[] data);
}

public sealed class DpapiBox : ISecretBox
{
    static readonly byte[] Entropy = Encoding.UTF8.GetBytes("Postix data v1");
    public byte[] Protect(byte[] plain) =>
        OperatingSystem.IsWindows() ? ProtectedData.Protect(plain, Entropy, DataProtectionScope.CurrentUser) : throw new PlatformNotSupportedException();
    public byte[]? Unprotect(byte[] data)
    {
        if (!OperatingSystem.IsWindows()) return null;
        try { return ProtectedData.Unprotect(data, Entropy, DataProtectionScope.CurrentUser); } catch { return null; }
    }
}

public sealed class AesFileBox(byte[] key) : ISecretBox
{
    public static AesFileBox ForDirectory(string dir)
    {
        Directory.CreateDirectory(dir);
        var path = Path.Combine(dir, "dev.key");
        if (!File.Exists(path))
        {
            File.WriteAllBytes(path, RandomNumberGenerator.GetBytes(32));
            if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(path, UnixFileMode.UserRead | UnixFileMode.UserWrite);
        }
        return new(File.ReadAllBytes(path));
    }
    public byte[] Protect(byte[] plain)
    {
        var nonce = RandomNumberGenerator.GetBytes(12);
        var cipher = new byte[plain.Length];
        var tag = new byte[16];
        using var aes = new AesGcm(key, 16);
        aes.Encrypt(nonce, plain, cipher, tag);
        return [.. nonce, .. cipher, .. tag];
    }
    public byte[]? Unprotect(byte[] data)
    {
        if (data.Length < 28) return null;
        try
        {
            var plain = new byte[data.Length - 28];
            using var aes = new AesGcm(key, 16);
            aes.Decrypt(data.AsSpan(0, 12), data.AsSpan(12, plain.Length), data.AsSpan(12 + plain.Length, 16), plain);
            return plain;
        }
        catch { return null; }
    }
}

/// A data file encrypted with the store's box (DPAPI on Windows): "PSTXW1" + the box's bytes.
/// Files without the mark are plain JSON from older versions.
public static class Sealed
{
    static readonly byte[] Magic = "PSTXW1"u8.ToArray();
    public static bool IsSealed(byte[] d) => d.AsSpan().StartsWith(Magic);
    public static byte[] Seal(ISecretBox box, byte[] plain) => [.. Magic, .. box.Protect(plain)];
    /// The plain bytes; null when the box can't open them (another Windows user or PC).
    public static byte[]? Open(ISecretBox box, byte[] data, out bool wasPlain)
    {
        wasPlain = !IsSealed(data);
        return wasPlain ? data : box.Unprotect(data[Magic.Length..]);
    }
    public static void Write(ISecretBox box, string path, string json) => AtomicFile.Write(path, Seal(box, Encoding.UTF8.GetBytes(json)));
    public static string? Read(ISecretBox box, string path)
    {
        if (!File.Exists(path)) return null;
        var plain = Open(box, File.ReadAllBytes(path), out _);
        return plain == null ? null : Encoding.UTF8.GetString(plain);
    }
}

public sealed class UndecryptableException() : Exception("it is encrypted for another Windows user or PC");

public static class Paths
{
    /// %APPDATA%\Postix on Windows; POSTIX_DATA overrides it (tests).
    public static string Data => Environment.GetEnvironmentVariable("POSTIX_DATA") is { Length: > 0 } d ? d
        : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Postix");
    public static string Logs => Path.Combine(Data, "Logs");
    public static ISecretBox DefaultBox(string dir) => OperatingSystem.IsWindows() ? new DpapiBox() : AesFileBox.ForDirectory(dir);
}

/// One line per event; never bodies, header values, variable values or query values.
public static class Log
{
    static readonly object gate = new();
    public static string? Directory { get; set; }
    public static void Info(string cat, string msg) => Write("INFO", cat, msg);
    public static void Error(string cat, string msg) => Write("ERROR", cat, msg);
    static void Write(string level, string cat, string msg)
    {
        if (Directory == null) return;
        try
        {
            lock (gate)
            {
                System.IO.Directory.CreateDirectory(Directory);
                var file = Path.Combine(Directory, "postix.log");
                if (File.Exists(file) && new FileInfo(file).Length > 5 << 20)
                {
                    for (int i = 2; i >= 1; i--) { var a = file + "." + i; if (File.Exists(a)) File.Move(a, file + "." + (i + 1), true); }
                    File.Move(file, file + ".1", true);
                }
                File.AppendAllText(file, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss.fff} {level} [{cat}] {msg}\n");
            }
        }
        catch { }
    }
}

/// The workspace as JSON files, one per collection and environment, so a damaged file loses only itself.
/// Values of Secret rows go to secrets.bin (encrypted for this Windows user); the JSON keeps the row with an empty value.
/// Deleted collections and environments are moved to Trash, never erased.
public sealed class WorkspaceStore
{
    public string Directory { get; }
    readonly ISecretBox box;
    readonly object gate = new();
    readonly HashSet<string> unreadable = new();
    bool loaded;
    readonly Dictionary<string, string> written = new();
    /// Secret values of environments whose file couldn't be read: kept as they were.
    Dictionary<string, string> foreignSecrets = new();
    bool secretsUnreadable;

    /// Writes data files encrypted when true (Settings → Features → "Encrypt data files"), plain JSON when false.
    /// Encrypted files are read either way; on load, files not in the chosen form are rewritten.
    public bool Seal { get; set; } = true;

    public WorkspaceStore(string? directory = null, ISecretBox? box = null)
    {
        Directory = directory ?? Paths.Data;
        this.box = box ?? Paths.DefaultBox(Directory);
    }

    string Dir(string name) => Path.Combine(Directory, name);
    string SecretsFile => Dir("secrets.bin");

    /// A data file as text: encrypted files are opened with the box, plain ones (older versions) read as they are.
    string ReadData(string path, ref bool rewrite)
    {
        var plain = Sealed.Open(box, File.ReadAllBytes(path), out var wasPlain) ?? throw new UndecryptableException();
        if (wasPlain == Seal) rewrite = true;
        else written[path] = Convert.ToBase64String(SHA256.HashData(plain));
        return Encoding.UTF8.GetString(plain);
    }

    sealed class State
    {
        public Guid? ActiveEnvironmentId { get; set; }
        public List<Guid> CollectionOrder { get; set; } = new();
        public List<Guid> EnvironmentOrder { get; set; } = new();
    }

    static string SecretId(string owner, EnvVariable v) => owner + "/" + v.Id;

    public (Workspace, List<string>) Load()
    {
        lock (gate)
        {
            var ws = new Workspace();
            var problems = new List<string>();
            unreadable.Clear();
            loaded = true;
            bool plainFiles = false;
            List<T> Read<T>(string sub)
            {
                var dir = Dir(sub);
                if (!System.IO.Directory.Exists(dir)) return new();
                var list = new List<T>();
                foreach (var f in System.IO.Directory.GetFiles(dir, "*.json").OrderBy(f => f, StringComparer.Ordinal))
                {
                    try { list.Add(Json.Read<T>(ReadData(f, ref plainFiles)) ?? throw new InvalidDataException("empty")); }
                    catch (Exception e) { unreadable.Add(Path.GetFileName(f)); problems.Add($"Could not read {sub}/{Path.GetFileName(f)}: {e.Message}"); }
                }
                return list;
            }
            State state = new();
            try { if (File.Exists(Dir("state.json"))) state = Json.Read<State>(ReadData(Dir("state.json"), ref plainFiles)) ?? new(); }
            catch (UndecryptableException) { unreadable.Add("state.json"); }
            catch { }
            ws.Collections = Ordered(Read<RequestCollection>("collections"), state.CollectionOrder, c => c.Id);
            ws.Environments = Ordered(Read<RequestEnvironment>("environments"), state.EnvironmentOrder, e => e.Id);
            if (File.Exists(Dir("globals.json")))
            {
                try { ws.Globals = Json.Read<List<EnvVariable>>(ReadData(Dir("globals.json"), ref plainFiles)) ?? new(); }
                catch (Exception e) { unreadable.Add("globals.json"); problems.Add("Could not read globals.json: " + e.Message); }
            }
            if (state.ActiveEnvironmentId is Guid id && ws.Environments.Any(e => e.Id == id)) ws.ActiveEnvironmentId = id;

            // Secrets
            var secrets = new Dictionary<string, string>();
            secretsUnreadable = false;
            loaded = true;
            if (File.Exists(SecretsFile))
            {
                var plain = box.Unprotect(File.ReadAllBytes(SecretsFile));
                if (plain == null)
                {
                    secretsUnreadable = true;
                    problems.Add("Secret values could not be decrypted (another Windows user or PC?): secrets.bin is kept as it is");
                }
                else secrets = Json.Read<Dictionary<string, string>>(Encoding.UTF8.GetString(plain)) ?? new();
            }
            bool plainSecrets = false;
            void Fill(List<EnvVariable> rows, string owner)
            {
                foreach (var v in rows.Where(v => v.Type == EnvValueType.secret))
                {
                    if (v.Value.Length > 0) { plainSecrets = true; continue; }
                    if (secrets.TryGetValue(SecretId(owner, v), out var s)) v.Value = s;
                }
            }
            Fill(ws.Globals, "globals");
            foreach (var e in ws.Environments) Fill(e.Values, e.Id.ToString());
            var known = ws.Environments.Select(e => e.Id.ToString()).Append("globals").ToHashSet();
            foreignSecrets = secrets.Where(p => !known.Contains(p.Key.Split('/')[0])).ToDictionary(p => p.Key, p => p.Value);
            if ((plainSecrets && !secretsUnreadable) || plainFiles)
            {
                try { SaveLocked(ws); Log.Info("store", plainFiles ? (Seal ? "Encrypted the data files" : "Decrypted the data files (encryption is off)") : "Moved secret values out of the environment files"); }
                catch (Exception e) { Log.Error("store", "Could not update the data files: " + e.Message); }
            }
            if (Seal) SealTrash();
            return (ws, problems);
        }
    }

    public void Save(Workspace ws) { lock (gate) SaveLocked(ws); }

    void SaveLocked(Workspace live)
    {
        System.IO.Directory.CreateDirectory(Directory);
        var ws = Json.Clone(live);
        // A store that saves without loading first must not overwrite secrets it can't read
        if (!loaded && File.Exists(SecretsFile) && box.Unprotect(File.ReadAllBytes(SecretsFile)) == null) secretsUnreadable = true;
        // ...nor data files it can't decrypt (they'd look deleted and go to Trash, or be overwritten)
        if (!loaded) foreach (var f in new[] { "collections", "environments" }.Where(d => System.IO.Directory.Exists(Dir(d))).SelectMany(d => System.IO.Directory.GetFiles(Dir(d), "*.json")).Concat(new[] { Dir("globals.json"), Dir("state.json") }).Where(File.Exists))
            if (Sealed.Open(box, File.ReadAllBytes(f), out _) == null) unreadable.Add(Path.GetFileName(f));
        var secrets = new Dictionary<string, string>(foreignSecrets);
        // A secrets file we couldn't read is never overwritten: values stay in the JSON instead.
        void Stash(List<EnvVariable> rows, string owner)
        {
            if (secretsUnreadable) return;
            foreach (var v in rows.Where(v => v.Type == EnvValueType.secret)) { secrets[SecretId(owner, v)] = v.Value; v.Value = ""; }
        }
        Stash(ws.Globals, "globals");
        foreach (var e in ws.Environments) Stash(e.Values, e.Id.ToString());
        if (!secretsUnreadable) WriteIfChanged(SecretsFile, box.Protect(Encoding.UTF8.GetBytes(Json.Write(secrets, false))), compare: false, seal: false);

        void Sync<T>(string sub, List<T> items, Func<T, Guid> id)
        {
            var dir = Dir(sub);
            System.IO.Directory.CreateDirectory(dir);
            var keep = new HashSet<string>();
            foreach (var item in items)
            {
                var name = id(item) + ".json";
                keep.Add(name);
                WriteIfChanged(Path.Combine(dir, name), Encoding.UTF8.GetBytes(Json.Write(item)));
            }
            foreach (var f in System.IO.Directory.GetFiles(dir, "*.json"))
            {
                var n = Path.GetFileName(f);
                if (keep.Contains(n) || unreadable.Contains(n)) continue;
                var trash = Dir("Trash");
                System.IO.Directory.CreateDirectory(trash);
                try { File.Move(f, Path.Combine(trash, $"{sub}-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}-{n}"), true); } catch { }
                written.Remove(f);
            }
        }
        Sync("collections", ws.Collections, c => c.Id);
        Sync("environments", ws.Environments, e => e.Id);
        if (!unreadable.Contains("globals.json")) WriteIfChanged(Dir("globals.json"), Encoding.UTF8.GetBytes(Json.Write(ws.Globals)));
        var state = new State { ActiveEnvironmentId = ws.ActiveEnvironmentId, CollectionOrder = ws.Collections.Select(c => c.Id).ToList(), EnvironmentOrder = ws.Environments.Select(e => e.Id).ToList() };
        if (!unreadable.Contains("state.json")) WriteIfChanged(Dir("state.json"), Encoding.UTF8.GetBytes(Json.Write(state)));
    }

    /// Every data file is written encrypted; unchanged ones aren't rewritten.
    void WriteIfChanged(string path, byte[] data, bool compare = true, bool seal = true)
    {
        var key = Convert.ToBase64String(SHA256.HashData(data));
        if (compare && written.TryGetValue(path, out var k) && k == key && File.Exists(path)) return;
        AtomicFile.Write(path, seal && Seal ? Sealed.Seal(box, data) : data);
        written[path] = key;
    }

    /// Deleted items in Trash were plain JSON before encryption: encrypt them in place too.
    void SealTrash()
    {
        var trash = Dir("Trash");
        if (!System.IO.Directory.Exists(trash)) return;
        foreach (var f in System.IO.Directory.GetFiles(trash, "*.json"))
            try { var d = File.ReadAllBytes(f); if (!Sealed.IsSealed(d)) AtomicFile.Write(f, Sealed.Seal(box, d)); } catch { }
    }

    static List<T> Ordered<T>(List<T> items, List<Guid> order, Func<T, Guid> id)
    {
        var rank = order.Select((g, i) => (g, i)).GroupBy(p => p.g).ToDictionary(g => g.Key, g => g.First().i);
        return items.Select((x, i) => (x, i)).OrderBy(p => rank.TryGetValue(id(p.x), out var r) ? r : int.MaxValue).ThenBy(p => p.i).Select(p => p.x).ToList();
    }
}

public static class AtomicFile
{
    public static void Write(string path, byte[] data)
    {
        System.IO.Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var tmp = path + ".tmp";
        File.WriteAllBytes(tmp, data);
        File.Move(tmp, path, true);
        if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(path, UnixFileMode.UserRead | UnixFileMode.UserWrite);
    }
}

public sealed class HistoryItem
{
    public string Name { get; set; } = "";
    public RequestSpec Spec { get; set; } = new();
    public Execution Execution { get; set; } = new();
    public Guid? CollectionId { get; set; }
    public Guid? NodeId { get; set; }
}

/// History holds requests as sent, real tokens included: stored encrypted (history.bin).
/// A history that can't be decrypted is moved aside, never erased.
public sealed class HistoryStore(string? directory = null, ISecretBox? box = null, int limit = 1000)
{
    public const int FullBodies = 100;
    public const int BodyLimit = 2 << 20;
    readonly string dir = directory ?? Paths.Data;
    readonly ISecretBox box = box ?? Paths.DefaultBox(directory ?? Paths.Data);
    public string File_ => Path.Combine(dir, "history.bin");

    public List<HistoryItem> Load()
    {
        if (!File.Exists(File_)) return new();
        var plain = box.Unprotect(File.ReadAllBytes(File_));
        if (plain == null)
        {
            var aside = Path.Combine(dir, $"history-unreadable-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}.bin");
            try { File.Move(File_, aside); } catch { }
            Log.Error("history", "Could not decrypt history: moved aside as " + Path.GetFileName(aside));
            return new();
        }
        try { return Slimmed(Json.Read<List<HistoryItem>>(Encoding.UTF8.GetString(plain)) ?? new()); } catch { return new(); }
    }

    public void Save(List<HistoryItem> items) =>
        AtomicFile.Write(File_, box.Protect(Encoding.UTF8.GetBytes(Json.Write(items.Take(limit).ToList(), false))));

    public static List<HistoryItem> Adding(HistoryItem item, List<HistoryItem> items, int limit = 1000)
    {
        if (item.Execution.Response is { } r && r.Body.Length > BodyLimit) { r.Body = r.Body[..BodyLimit]; item.Execution.Note = "Body cut to 2 MB in History"; }
        return Slimmed(new[] { item }.Concat(items).Take(limit).ToList());
    }

    /// Only the newest FullBodies items keep bodies: the file stays small, so launch and Send stay fast.
    public static List<HistoryItem> Slimmed(List<HistoryItem> items)
    {
        for (int i = FullBodies; i < items.Count; i++)
        {
            var ex = items[i].Execution;
            if ((ex.Response?.Body.Length ?? 0) == 0 && (ex.Sent?.Body?.Length ?? 0) == 0) continue;
            if (ex.Response != null) ex.Response.Body = Array.Empty<byte>();
            if (ex.Sent != null) ex.Sent.Body = null;
            ex.Note = $"Body not kept: History keeps bodies for the {FullBodies} newest requests";
        }
        return items;
    }

    /// History as a Postman collection: one folder per day, newest first.
    public static RequestCollection AsCollection(List<HistoryItem> items, string name = "Postix History")
    {
        var c = new RequestCollection { Name = name };
        foreach (var day in items.GroupBy(i => i.Execution.Date.Date).OrderByDescending(g => g.Key))
            c.Items.Add(Node.Folder(day.Key.ToString("yyyy-MM-dd"), day.Select(h => Node.Request($"{h.Execution.Date:HH:mm:ss} {h.Name}", h.Spec.Copy()))));
        return c;
    }
}

/// Open tabs, the theme and window size: kept between launches.
public sealed class AppSettings
{
    public string Theme { get; set; } = "System";
    public double Width { get; set; } = 1280;
    public double Height { get; set; } = 800;
    public double SidebarWidth { get; set; } = 280;
    /// The first-launch hint next to the bug button was seen.
    public bool BugHintSeen { get; set; }
    /// "Lock Postix with Windows Hello": nothing is shown until Windows Hello (face, fingerprint or PIN).
    public bool AppLock { get; set; }
    /// Settings → Features (all off until switched on).
    public bool EncryptFiles { get; set; }
    public bool PasswordExport { get; set; }
    public bool AppLockFeature { get; set; }
    /// Settings → Features: the functions switched off (all others are on). See Feature.
    public Dictionary<string, bool> Flags { get; set; } = new();

    public static string FileIn(string dir) => Path.Combine(dir, "settings.json");
    /// Settings hold no data (theme, sizes, switches): plain JSON, so the switches are read before any key is needed.
    public static AppSettings Load(string dir, ISecretBox box) { try { return Json.Read<AppSettings>(Sealed.Read(box, FileIn(dir)) ?? "") ?? new(); } catch { return new(); } }
    public void Save(string dir, ISecretBox box) { try { AtomicFile.Write(FileIn(dir), Encoding.UTF8.GetBytes(Json.Write(this))); } catch { } }
}
