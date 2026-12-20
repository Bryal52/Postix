using System.Text.Json;

namespace Postix.Core;

/// Postix's own settings (Online/Offline, …) in one file that is ALWAYS encrypted (DPAPI on Windows),
/// whatever "Encrypt data files" says. A file that can't be opened is set aside, never overwritten,
/// and the defaults are used.
public sealed class AppSettingsStore(string file, ISecretBox box)
{
    public sealed class Settings
    {
        /// Offline unless the user chose Online.
        public bool Online { get; set; }
    }

    readonly object gate = new();
    public string File { get; } = file;
    /// What happened on the last load, for the log ("set aside …").
    public string? Problem { get; private set; }

    public static string DefaultFile => Path.Combine(Paths.Data, "settings.bin");
    public static AppSettingsStore ForApp() => new(DefaultFile, Paths.DefaultBox(Paths.Data));

    public Settings Load()
    {
        lock (gate)
        {
            Problem = null;
            if (!System.IO.File.Exists(File)) return new();
            try
            {
                var data = System.IO.File.ReadAllBytes(File);
                // Never trust a plain file: settings are always written sealed.
                if (Sealed.IsSealed(data) && Sealed.Open(box, data, out _) is { } plain
                    && JsonSerializer.Deserialize<Settings>(plain) is { } s) return s;
            }
            catch { }
            var aside = Path.Combine(Path.GetDirectoryName(File)!, $"settings-unreadable-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}.bin");
            try { System.IO.File.Move(File, aside); } catch { }
            Problem = $"Could not read the settings file; kept it as {Path.GetFileName(aside)} and started Offline";
            return new();
        }
    }

    /// False when it couldn't be encrypted or written (then nothing is written).
    public bool Save(Settings s)
    {
        lock (gate)
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(File)!);
                AtomicFile.Write(File, Sealed.Seal(box, JsonSerializer.SerializeToUtf8Bytes(s)));
                return true;
            }
            catch { return false; }
        }
    }
}
