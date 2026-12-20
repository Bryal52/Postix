using System.Text;
using System.Text.RegularExpressions;

namespace Postix.Core;

/// A small, safe Markdown → HTML renderer for descriptions in the documentation (the same as Markdown.swift).
/// Everything is HTML-escaped first; raw HTML in the text is shown as text, never run.
/// Covers what descriptions use: headings, paragraphs, lists, block quotes, code (fenced and inline),
/// tables, rules, links (http, https, mailto and #anchors only), bold, italic and strikethrough.
public static class Markdown
{
    static string TrimSpaces(string s) => s.Trim(' ', '\t', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', '　');

    public static string Html(string source)
    {
        var lines = source.Replace("\r\n", "\n").Replace("\r", "\n").Split('\n');
        var output = new List<string>();
        var i = 0;
        var paragraph = new List<string>();

        void FlushParagraph()
        {
            if (paragraph.Count == 0) return;
            var text = string.Join("\n", paragraph.Select((l, n) =>
            {
                var hardBreak = l.EndsWith("  ") && n < paragraph.Count - 1;
                return Inline(TrimSpaces(l)) + (hardBreak ? "<br>" : "");
            }));
            output.Add($"<p>{text}</p>");
            paragraph.Clear();
        }

        while (i < lines.Length)
        {
            var line = lines[i];
            var t = TrimSpaces(line);

            // Fenced code
            if (t.StartsWith("```") || t.StartsWith("~~~"))
            {
                FlushParagraph();
                var fence = t[..3];
                var lang = new string(TrimSpaces(t[3..]).Where(c => char.IsLetter(c) || char.IsNumber(c) || c == '-' || c == '+').ToArray());
                var code = new List<string>();
                i++;
                while (i < lines.Length && !TrimSpaces(lines[i]).StartsWith(fence)) { code.Add(lines[i]); i++; }
                i++;
                var cls = lang.Length == 0 ? "" : $" class=\"language-{lang}\"";
                output.Add($"<pre><code{cls}>{Escape(string.Join("\n", code))}</code></pre>");
                continue;
            }
            if (t.Length == 0) { FlushParagraph(); i++; continue; }

            // Heading
            if (Heading(t) is { } h)
            {
                FlushParagraph();
                output.Add($"<h{h.level}>{Inline(h.text)}</h{h.level}>");
                i++; continue;
            }
            // Rule
            if (IsRule(t)) { FlushParagraph(); output.Add("<hr>"); i++; continue; }

            // Table: a header row followed by a |---|---| row
            if ((t.StartsWith("|") || (t.Contains('|') && i + 1 < lines.Length && IsTableSeparator(lines[i + 1])))
                && i + 1 < lines.Length && IsTableSeparator(lines[i + 1]))
            {
                FlushParagraph();
                var head = Cells(t);
                var aligns = Cells(lines[i + 1]).Select(c =>
                {
                    bool l = c.StartsWith(":"), r = c.EndsWith(":");
                    return l && r ? " style=\"text-align:center\"" : r ? " style=\"text-align:right\"" : "";
                }).ToList();
                var rows = new List<List<string>>();
                i += 2;
                while (i < lines.Length && lines[i].Contains('|') && TrimSpaces(lines[i]).Length > 0) { rows.Add(Cells(lines[i])); i++; }
                string Align(int n) => n < aligns.Count ? aligns[n] : "";
                var sb = new StringBuilder("<table><thead><tr>");
                for (int n = 0; n < head.Count; n++) sb.Append($"<th{Align(n)}>{Inline(head[n])}</th>");
                sb.Append("</tr></thead><tbody>");
                foreach (var r in rows)
                {
                    sb.Append("<tr>");
                    for (int n = 0; n < head.Count; n++) sb.Append($"<td{Align(n)}>{Inline(n < r.Count ? r[n] : "")}</td>");
                    sb.Append("</tr>");
                }
                output.Add(sb + "</tbody></table>");
                continue;
            }

            // Block quote
            if (t.StartsWith(">"))
            {
                FlushParagraph();
                var quoted = new List<string>();
                while (i < lines.Length)
                {
                    var q = TrimSpaces(lines[i]);
                    if (!q.StartsWith(">")) break;
                    quoted.Add(q[1..].Trim(' '));
                    i++;
                }
                output.Add($"<blockquote>{Html(string.Join("\n", quoted))}</blockquote>");
                continue;
            }

            // Lists
            if (ListItem(line) is { } first)
            {
                FlushParagraph();
                var ordered = first.ordered;
                var items = new List<string>();
                while (i < lines.Length && ListItem(lines[i]) is { } item && item.ordered == ordered)
                {
                    var text = item.text;
                    i++;
                    // Continuation lines (indented, not a new item)
                    while (i < lines.Length && TrimSpaces(lines[i]).Length > 0 && ListItem(lines[i]) == null
                           && (lines[i].StartsWith("  ") || lines[i].StartsWith("\t")))
                    {
                        text += " " + TrimSpaces(lines[i]); i++;
                    }
                    items.Add($"<li>{Inline(text)}</li>");
                }
                var tag = ordered ? "ol" : "ul";
                output.Add($"<{tag}>{string.Concat(items)}</{tag}>");
                continue;
            }

            paragraph.Add(line);
            i++;
        }
        FlushParagraph();
        return string.Join("\n", output);
    }

    // MARK: Inline

    /// One line of text: code spans stay literal; the rest gets links and emphasis.
    public static string Inline(string s)
    {
        var sb = new StringBuilder();
        var rest = s;
        int open;
        while ((open = rest.IndexOf('`')) >= 0)
        {
            sb.Append(Emphasis(Escape(rest[..open])));
            var after = rest[(open + 1)..];
            var close = after.IndexOf('`');
            if (close >= 0)
            {
                sb.Append($"<code>{Escape(after[..close])}</code>");
                rest = after[(close + 1)..];
            }
            else
            {
                sb.Append('`');
                rest = after;
            }
        }
        return sb + Emphasis(Escape(rest));
    }

    static readonly Regex Link = new(@"\[([^\]]+)\]\(([^)\s]+)\)");
    static readonly Regex Bold = new(@"(\*\*|__)(?=\S)(.+?)(?<=\S)\1");
    static readonly Regex Italic = new(@"(?<![\w*])(\*|_)(?=\S)(.+?)(?<=\S)\1(?![\w*])");
    static readonly Regex Strike = new(@"~~(?=\S)(.+?)(?<=\S)~~");

    /// `s` is already escaped: no tag or quote can come from the text itself.
    static string Emphasis(string s)
    {
        var t = Link.Replace(s, m =>
        {
            var url = m.Groups[2].Value;
            var lower = url.ToLowerInvariant();
            if (!(lower.StartsWith("http://") || lower.StartsWith("https://") || lower.StartsWith("mailto:") || lower.StartsWith("#")))
                return m.Groups[1].Value;   // javascript: and the like: just the text
            var ext = lower.StartsWith("#") ? "" : " target=\"_blank\" rel=\"noopener noreferrer\"";
            return $"<a href=\"{url}\"{ext}>{m.Groups[1].Value}</a>";
        });
        t = Bold.Replace(t, m => $"<strong>{m.Groups[2].Value}</strong>");
        t = Italic.Replace(t, m => $"<em>{m.Groups[2].Value}</em>");
        t = Strike.Replace(t, m => $"<del>{m.Groups[1].Value}</del>");
        return t;
    }

    // MARK: Blocks

    static (int level, string text)? Heading(string t)
    {
        var hashes = t.TakeWhile(c => c == '#').Count();
        if (hashes < 1 || hashes > 6) return null;
        var rest = t[hashes..];
        if (!(rest.Length == 0 || rest[0] == ' ')) return null;
        var text = TrimSpaces(rest);
        while (text.EndsWith("#")) text = text[..^1];
        return (hashes, TrimSpaces(text));
    }

    static bool IsRule(string t)
    {
        var c = t.Replace(" ", "");
        if (c.Length < 3 || !"-*_".Contains(c[0])) return false;
        return c.All(x => x == c[0]);
    }

    static bool IsTableSeparator(string line)
    {
        var t = TrimSpaces(line);
        if (!(t.Contains('-') && (t.Contains('|') || t.StartsWith(":") || t.StartsWith("-")))) return false;
        return t.All(c => "|:- \t".Contains(c)) && Cells(t).All(c => c.Contains('-'));
    }

    static List<string> Cells(string line)
    {
        var t = TrimSpaces(line);
        if (t.StartsWith("|")) t = t[1..];
        if (t.EndsWith("|")) t = t[..^1];
        return t.Split('|').Select(TrimSpaces).ToList();
    }

    static (bool ordered, string text)? ListItem(string line)
    {
        var t = TrimSpaces(line);
        if (t.Length > 1 && "-*+".Contains(t[0]) && t[1] == ' ')
        {
            if (IsRule(t)) return null;
            return (false, t[2..]);
        }
        var digits = t.TakeWhile(char.IsNumber).Count();
        if (digits > 0 && digits <= 9)
        {
            var rest = t[digits..];
            if (rest.Length > 1 && (rest[0] == '.' || rest[0] == ')') && rest[1] == ' ')
                return (true, rest[2..]);
        }
        return null;
    }

    // MARK: Escaping

    public static string Escape(string s)
    {
        var sb = new StringBuilder(s.Length + 16);
        foreach (var c in s)
        {
            switch (c)
            {
                case '&': sb.Append("&amp;"); break;
                case '<': sb.Append("&lt;"); break;
                case '>': sb.Append("&gt;"); break;
                case '"': sb.Append("&quot;"); break;
                case '\'': sb.Append("&#39;"); break;
                default: sb.Append(c); break;
            }
        }
        return sb.ToString();
    }
}
