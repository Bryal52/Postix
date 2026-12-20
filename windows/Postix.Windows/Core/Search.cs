using System.Globalization;

namespace Postix.Core;

/// Ctrl+K: one search over collections (names, URLs, headers, bodies, scripts), environments (names and
/// variable names — never values), history and the response bodies kept in history. Same rules as on the Mac.
public static class Search
{
    public enum Section { Requests, Collections, Environments, History, Responses }

    public static string Title(Section s) => s switch
    {
        Section.Requests => "Requests",
        Section.Collections => "Collections & Folders",
        Section.Environments => "Environments",
        Section.History => "History",
        _ => "Responses",
    };

    public abstract record Target
    {
        public sealed record Request(Guid CollectionId, Guid NodeId) : Target;
        public sealed record Collection(Guid Id) : Target;
        public sealed record Folder(Guid CollectionId, Guid FolderId) : Target;
        public sealed record Environment(Guid Id) : Target;
        public sealed record Globals : Target;
        /// A history item, by its execution's id.
        public sealed record History(Guid ExecutionId) : Target;
    }

    public sealed class Hit
    {
        public string Id { get; init; } = "";
        public Section Section { get; init; }
        public string Title { get; init; } = "";
        /// Where it is: "Bank / Payments", or "200 · 16 Dec 12:03".
        public string Subtitle { get; init; } = "";
        /// The matching text with the match roughly in the middle; null when the title itself matched.
        public string? Snippet { get; init; }
        /// Where the match is in Snippet (or in Title when there's no snippet).
        public int MatchStart { get; init; }
        public int MatchLength { get; init; }
        /// Which part matched: "Name", "URL", "Header", "Body", "Script", "Variable", "Response".
        public string Field { get; init; } = "";
        public string? Method { get; init; }
        public Target Target { get; init; } = new Target.Globals();
        internal int Rank { get; init; }
    }

    /// At most this many hits per section; the panel shows "n of total" when there are more.
    public const int PerSection = 30;

    public sealed class Result
    {
        public List<Hit> Hits { get; } = new();
        public Dictionary<Section, int> Totals { get; } = new();
        public bool IsEmpty => Hits.Count == 0;
    }

    public static Result Run(string query, Workspace ws, IReadOnlyList<HistoryItem> history, Func<bool>? cancelled = null)
    {
        var q = query.Trim();
        var result = new Result();
        if (q.Length == 0) return result;
        cancelled ??= () => false;
        var hits = new List<Hit>();
        var lower = q.ToLowerInvariant();

        // OrdinalIgnoreCase is vectorised in .NET: fast on big bodies, and it folds Cyrillic too.
        int Find(string text) => text.Length == 0 ? -1 : text.IndexOf(q, StringComparison.OrdinalIgnoreCase);

        bool TitleHit(Section section, string id, string title, string subtitle, Target target, int rank, string? method = null)
        {
            var at = Find(title);
            if (at < 0) return false;
            var exact = title.ToLowerInvariant() == lower;
            hits.Add(new Hit
            {
                Id = id, Section = section, Title = title, Subtitle = subtitle, MatchStart = at, MatchLength = q.Length,
                Field = "Name", Method = method, Target = target, Rank = rank + (exact ? 0 : at == 0 ? 1 : 2),
            });
            return true;
        }

        bool TextHit(Section section, string id, string title, string subtitle, string field, string text, Target target, int rank, string? method = null)
        {
            if (text.Length == 0) return false;
            var at = Find(text);
            if (at < 0) return false;
            var (snip, start) = Snippet(text, at, q.Length);
            hits.Add(new Hit
            {
                Id = id, Section = section, Title = title, Subtitle = subtitle, Snippet = snip, MatchStart = start, MatchLength = q.Length,
                Field = field, Method = method, Target = target, Rank = rank,
            });
            return true;
        }

        foreach (var c in ws.Collections)
        {
            if (cancelled()) return new Result();
            TitleHit(Section.Collections, "c-" + c.Id, c.Name, "Collection", new Target.Collection(c.Id), 0);
            void Walk(List<Node> items, List<string> trail)
            {
                foreach (var n in items)
                {
                    if (n.IsFolder)
                    {
                        TitleHit(Section.Collections, "f-" + n.Id, n.Name, string.Join(" / ", trail), new Target.Folder(c.Id, n.Id), 10);
                        Walk(n.Items, trail.Append(n.Name).ToList());
                        continue;
                    }
                    var spec = n.Spec ?? new RequestSpec();
                    var target = new Target.Request(c.Id, n.Id);
                    var where = string.Join(" / ", trail);
                    var id = "r-" + n.Id;
                    var m = spec.Method.ToUpperInvariant();
                    // One hit per request: the best field wins.
                    if (TitleHit(Section.Requests, id, n.Name, where, target, 0, m)) continue;
                    if (TextHit(Section.Requests, id, n.Name, where, "URL", spec.Url, target, 10, m)) continue;
                    var headers = string.Join("\n", spec.Headers.Select(h => h.Key + ": " + h.Value));
                    if (TextHit(Section.Requests, id, n.Name, where, "Header", headers, target, 20, m)) continue;
                    if (TextHit(Section.Requests, id, n.Name, where, "Body", BodyText(spec.Body), target, 30, m)) continue;
                    TextHit(Section.Requests, id, n.Name, where, "Script", n.Scripts.Pre + "\n" + n.Scripts.Post, target, 40, m);
                }
            }
            Walk(c.Items, new List<string> { c.Name });
        }

        foreach (var e in ws.Environments)
        {
            if (TitleHit(Section.Environments, "e-" + e.Id, e.Name, "Environment", new Target.Environment(e.Id), 0)) continue;
            // Variable names only: values may be secrets.
            TextHit(Section.Environments, "e-" + e.Id, e.Name, "Environment", "Variable", string.Join("\n", e.Values.Select(v => v.Key)), new Target.Environment(e.Id), 10);
        }
        TextHit(Section.Environments, "globals", "Globals", "Globals", "Variable", string.Join("\n", ws.Globals.Select(v => v.Key)), new Target.Globals(), 10);

        foreach (var h in history)
        {
            if (cancelled()) return new Result();
            var ex = h.Execution;
            var status = ex.Response?.Status.ToString() ?? (ex.Error == null ? "—" : "Error");
            var sub = status + " · " + ex.Date.ToString("d MMM HH:mm", CultureInfo.InvariantCulture);
            var m = (ex.Sent?.Method ?? h.Spec.Method).ToUpperInvariant();
            var target = new Target.History(ex.Id);
            if (!TitleHit(Section.History, "h-" + ex.Id, h.Name, sub, target, 0, m))
                TextHit(Section.History, "h-" + ex.Id, h.Name, sub, "URL", h.Spec.Url, target, 10, m);
            if (ex.Response is { Body.Length: > 0 } r && r.Body.Length <= HistoryStore.BodyLimit && Utf8(r.Body) is { } text)
                TextHit(Section.Responses, "hr-" + ex.Id, h.Name, sub, "Response", text, target, 0, m);
        }

        // Best first within each section; equal ranks keep the order they were found in (history: newest first).
        var order = hits.Select((x, i) => (x, i)).ToDictionary(p => p.x, p => p.i);
        hits.Sort((a, b) => a.Section != b.Section ? a.Section.CompareTo(b.Section) : a.Rank != b.Rank ? a.Rank.CompareTo(b.Rank) : order[a].CompareTo(order[b]));
        foreach (Section s in Enum.GetValues<Section>())
        {
            var inSection = hits.Where(x => x.Section == s).ToList();
            if (inSection.Count > 0) result.Totals[s] = inSection.Count;
            result.Hits.AddRange(inSection.Take(PerSection));
        }
        return result;
    }

    static readonly System.Text.UTF8Encoding Strict = new(false, true);
    static string? Utf8(byte[] b) { try { return Strict.GetString(b); } catch { return null; } }

    public static string BodyText(Body b) => b.Mode switch
    {
        BodyMode.raw => b.Raw,
        BodyMode.graphql => b.GraphqlQuery + "\n" + b.GraphqlVariables,
        BodyMode.urlencoded => string.Join("\n", b.Urlencoded.Select(f => f.Key + "=" + f.Value)),
        BodyMode.formdata => string.Join("\n", b.Form.Select(f => f.Key + "=" + f.Value)),
        _ => "",
    };

    /// About 90 characters around the match, on one line. Returns the excerpt and where the match starts in it.
    public static (string text, int start) Snippet(string text, int at, int length)
    {
        const int before = 40, after = 50;
        var s = Math.Max(0, at - before);
        var e = Math.Min(text.Length, at + length + after);
        if (s > 0 && char.IsLowSurrogate(text[s])) s--;
        if (e < text.Length && char.IsLowSurrogate(text[e])) e++;
        static string Flat(string x) => x.Replace('\n', ' ').Replace('\t', ' ').Replace('\r', ' ');
        var head = (s > 0 ? "…" : "") + Flat(text[s..at]);
        var hit = Flat(text.Substring(at, length));
        var tail = Flat(text[(at + length)..e]) + (e < text.Length ? "…" : "");
        return (head + hit + tail, head.Length);
    }
}
