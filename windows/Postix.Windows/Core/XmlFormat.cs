using System.Text;

namespace Postix.Core;

/// Pretty XML: one element per line, indented; short text stays on its element's line. Nothing reordered or re-escaped.
public static class XmlFormat
{
    enum K { Open, Close, Empty, Text, Other }
    sealed record Tok(K Kind, string Text, string Name = "");

    /// XML rather than HTML (HTML has void tags like <br> that never close).
    public static bool LooksLikeXml(string s)
    {
        var t = s.TrimStart(' ', '\t', '\r', '\n', '﻿');
        if (!t.StartsWith('<')) return false;
        var head = t[..Math.Min(200, t.Length)].ToLowerInvariant();
        return !head.StartsWith("<!doctype html") && !head.StartsWith("<html");
    }

    static List<Tok>? Tokens(string s)
    {
        var o = new List<Tok>();
        int i = 0;
        while (i < s.Length)
        {
            if (s[i] == '<')
            {
                (string open, string close)? special = s.AsSpan(i).StartsWith("<!--") ? ("<!--", "-->") : s.AsSpan(i).StartsWith("<![CDATA[") ? ("<![CDATA[", "]]>") : s.AsSpan(i).StartsWith("<?") ? ("<?", "?>") : null;
                if (special is { } sp)
                {
                    var e = s.IndexOf(sp.close, i + sp.open.Length, StringComparison.Ordinal);
                    if (e < 0) return null;
                    var end = e + sp.close.Length;
                    o.Add(new(sp.open == "<![CDATA[" ? K.Text : K.Other, s[i..end])); i = end; continue;
                }
                int j = i + 1; char quote = '\0';
                while (j < s.Length)
                {
                    if (quote != '\0') { if (s[j] == quote) quote = '\0'; }
                    else if (s[j] is '"' or '\'') quote = s[j];
                    else if (s[j] == '>') break;
                    j++;
                }
                if (j >= s.Length) return null;
                var tag = s[i..(j + 1)];
                if (tag.StartsWith("<!")) o.Add(new(K.Other, tag));
                else if (tag.StartsWith("</")) o.Add(new(K.Close, tag, tag[2..^1].Trim()));
                else
                {
                    var name = new string(tag.Skip(1).TakeWhile(c => !char.IsWhiteSpace(c) && c != '/' && c != '>').ToArray());
                    if (name.Length == 0) return null;
                    o.Add(tag.EndsWith("/>") ? new(K.Empty, tag) : new(K.Open, tag, name));
                }
                i = j + 1;
            }
            else
            {
                var j = s.IndexOf('<', i); if (j < 0) j = s.Length;
                o.Add(new(K.Text, s[i..j])); i = j;
            }
        }
        return o;
    }

    /// null when it isn't well-formed enough to indent safely.
    public static string? Pretty(string s, string indent = "  ")
    {
        if (!LooksLikeXml(s) || Tokens(s) is not { } ts) return null;
        var lines = new List<string>(); var stack = new Stack<string>();
        string Pad() => string.Concat(Enumerable.Repeat(indent, stack.Count));
        for (int k = 0; k < ts.Count; k++)
        {
            var t = ts[k];
            switch (t.Kind)
            {
                case K.Text: { var v = t.Text.Trim(); if (v.Length > 0) lines.Add(Pad() + v); break; }
                case K.Other: case K.Empty: lines.Add(Pad() + t.Text); break;
                case K.Open:
                    if (k + 2 < ts.Count && ts[k + 1].Kind == K.Text && ts[k + 2].Kind == K.Close && ts[k + 2].Name == t.Name)
                    {
                        var v = ts[k + 1].Text.Trim();
                        if (!v.Contains('\n') && v.Length < 200) { lines.Add(Pad() + t.Text + v + $"</{t.Name}>"); k += 2; break; }
                    }
                    if (k + 1 < ts.Count && ts[k + 1].Kind == K.Close && ts[k + 1].Name == t.Name) { lines.Add(Pad() + t.Text + $"</{t.Name}>"); k += 1; break; }
                    lines.Add(Pad() + t.Text); stack.Push(t.Name); break;
                case K.Close:
                    if (stack.Count == 0 || stack.Peek() != t.Name) return null;
                    stack.Pop(); lines.Add(Pad() + $"</{t.Name}>"); break;
            }
        }
        return stack.Count == 0 && lines.Count > 0 ? string.Join("\n", lines) : null;
    }
}
