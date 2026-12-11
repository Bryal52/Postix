using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

namespace Postix.Core;

/// "Report a bug": a prefilled GitHub issue that the person reads and submits themselves (the same as on the Mac).
/// The issue is public, so log lines lose host names, queries, quoted names, e-mails and the user folder.
public static class BugReport
{
    public const string Repository = "Bryal52/Postix";
    public const int MaxUrlLength = 7_500;
    public const int LogLines = 200;

    public sealed record Report(string Title, string Body);

    public static Report Build(string description, string version, string system, string log, string? home = null)
    {
        var what = description.Trim();
        var first = what.Split('\n', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault()?.Trim() ?? "";
        var title = first.Length == 0 ? "Bug report" : first[..Math.Min(80, first.Length)];
        var lines = log.Replace("\r", "").Split('\n', StringSplitOptions.RemoveEmptyEntries).TakeLast(LogLines).Select(l => Clean(l, home)).ToList();
        var body = new StringBuilder();
        body.Append("### What happened\n\n").Append(what.Length == 0 ? "_(describe what you did and what went wrong)_" : what).Append("\n\n");
        body.Append($"### Environment\n\n- Postix {version}\n- {system}\n");
        if (lines.Count > 0) body.Append($"\n### Log (last {lines.Count} lines, host names and names hidden)\n\n```\n").Append(string.Join("\n", lines)).Append("\n```\n");
        return new Report(title, body.ToString());
    }

    public static string Clean(string line, string? home = null)
    {
        home ??= Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var s = line;
        if (home.Length > 3) s = s.Replace(home, "~", StringComparison.OrdinalIgnoreCase);
        s = Regex.Replace(s, @"(?i)([a-z]:\\users\\)[^\\\s""]+", "$1‹user›");
        s = Regex.Replace(s, @"/(Users|home)/[^/\s""]+", "/$1/‹user›");
        s = Regex.Replace(s, @"([a-zA-Z][a-zA-Z0-9+.-]*://)[^/\s""?#]+", "$1‹host›");
        s = Regex.Replace(s, @"\?[^\s""]*", "?‹query›");
        s = Regex.Replace(s, @"""[^""\n]*""", "\"‹name›\"");
        s = Regex.Replace(s, @"environment: (?!none\b|No Environment\b)[^,)\n]+", "environment: ‹name›");
        s = Regex.Replace(s, @"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}", "‹email›");
        return s;
    }

    public static string IssueUrl(Report r, string repository = Repository)
    {
        string Make(string body) =>
            $"https://github.com/{repository}/issues/new?title={Uri.EscapeDataString(r.Title)}&body={Uri.EscapeDataString(body)}&labels=bug";
        var b = r.Body;
        var url = Make(b);
        while (url.Length > MaxUrlLength)
        {
            var log = b.IndexOf("### Log (", StringComparison.Ordinal);
            var start = log < 0 ? -1 : b.IndexOf("```\n", log, StringComparison.Ordinal);
            var end = start < 0 ? -1 : b.IndexOf("\n```", start + 4, StringComparison.Ordinal);
            if (start < 0 || end < 0) { b = b[..Math.Max(0, b.Length - 500)]; url = Make(b); continue; }
            var lines = b[(start + 4)..end].Split('\n').ToList();
            if (lines.Count <= 1) b = b[..log] + "_(log left out: too long for a link)_\n" + b[(end + 4)..].TrimStart('\n');
            else
            {
                lines.RemoveRange(0, Math.Max(1, lines.Count / 5));
                b = b[..(start + 4)] + string.Join("\n", lines) + b[end..];
            }
            url = Make(b);
        }
        return url;
    }

    public static string ReadLog(string file, int maxBytes = 256 * 1024)
    {
        try
        {
            using var f = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            var size = f.Length;
            if (size > maxBytes) f.Seek(size - maxBytes, SeekOrigin.Begin);
            using var r = new StreamReader(f, Encoding.UTF8);
            var text = r.ReadToEnd();
            if (size > maxBytes && text.IndexOf('\n') is var nl and >= 0) text = text[(nl + 1)..];
            return text;
        }
        catch { return ""; }
    }

    public static string SystemDescription =>
        $"{RuntimeInformation.OSDescription.Trim()} ({RuntimeInformation.OSArchitecture.ToString().ToLowerInvariant()})";
}
