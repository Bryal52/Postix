using System.Diagnostics;
using System.Text;

namespace Postix.Core;

/// Ctrl+K search and Compare with… (the same checks as SearchDiffTests.swift on the Mac).
public static partial class SelfTest
{
    static void SearchDiffTests()
    {
        // MARK: Search
        var spec = new RequestSpec { Method = "POST", Url = "{{base}}/v1/card2card/transfer", Headers = { new KV("X-Idempotency-Key", "{{uuid}}") } };
        spec.Body.Mode = BodyMode.raw; spec.Body.Raw = "{\"amount\": 100000, \"currency\": \"UZS\"}";
        var transfer = Node.Request("Transfer money", spec, new Scripts { Post = "pm.test('ok', () => pm.response.to.have.status(200))" });
        var balance = Node.Request("Balance", new RequestSpec { Url = "{{base}}/v1/balance" });
        var folder = Node.Folder("Payments", new[] { transfer });
        var bank = new RequestCollection { Name = "Bank", Items = { folder, balance } };
        var ws = new Workspace();
        ws.Collections.Add(bank);
        ws.Environments.Add(new RequestEnvironment { Name = "Dev", Values = { new EnvVariable("cardToken", "SECRET-CARD-777", EnvValueType.secret) } });
        var ex = new Execution { Response = new HttpResult { Status = 200, Body = Encoding.UTF8.GetBytes("{\"status\":\"approved\",\"rrn\":\"ABC123456\"}"), DurationMs = 12 } };
        var h = new HistoryItem { Name = "Transfer money", Spec = spec.Copy(), Execution = ex };
        Search.Result Run(string q) => Search.Run(q, ws, new[] { h });

        Check(Run("").IsEmpty && Run("   ").IsEmpty, "search: empty query finds nothing");
        var byName = Run("transfer");
        Check(byName.Hits.FirstOrDefault() is { Section: Search.Section.Requests, Title: "Transfer money", Subtitle: "Bank / Payments" },
            "search: request by name first, with its path: " + string.Join(", ", byName.Hits.Select(x => x.Title)));
        Check(byName.Hits.Count(x => x.Section == Search.Section.Requests) == 1, "search: one hit per request even when name and URL match");
        Check(Run("CARD2CARD").Hits.FirstOrDefault() is { Field: "URL", Method: "POST" }, "search: case-insensitive URL match");
        Check(Run("idempotency").Hits.FirstOrDefault()?.Field == "Header", "search: header names");
        Check(Run("currency").Hits.FirstOrDefault() is { Field: "Body" } b && (b.Snippet ?? "").Contains("UZS"), "search: request body with a snippet");
        Check(Run("to.have.status").Hits.FirstOrDefault()?.Field == "Script", "search: scripts");
        Check(Run("payments").Hits.Any(x => x.Target is Search.Target.Folder f && f.FolderId == folder.Id), "search: folders");
        Check(Run("cardToken").Hits.Any(x => x.Section == Search.Section.Environments && x.Target is Search.Target.Environment e && e.Id == ws.Environments[0].Id), "search: environment variable names");
        Check(Run("SECRET-CARD").IsEmpty, "search: never variable values");
        var resp = Run("ABC123456").Hits;
        Check(resp.Count == 1 && resp[0].Section == Search.Section.Responses && resp[0].Target is Search.Target.History th && th.ExecutionId == ex.Id, "search: response bodies in history");
        var sec = Run("a").Hits.Select(x => x.Section).ToList();
        Check(sec.SequenceEqual(sec.OrderBy(x => x)), "search: grouped in section order");
        Check(Run("ТРАНСФЕР").IsEmpty && Search.Run("перевод", new Workspace { Collections = { new RequestCollection { Name = "Перевод денег" } } }, Array.Empty<HistoryItem>()).Hits.Count == 1,
            "search: Cyrillic is case-insensitive too");
        var longText = new string('x', 200) + "\nneedle\n" + new string('y', 200);
        var (snip, start) = Search.Snippet(longText, longText.IndexOf("needle", StringComparison.Ordinal), 6);
        Check(snip.Substring(start, 6) == "needle" && snip.StartsWith('…') && snip.EndsWith('…') && !snip.Contains('\n') && snip.Length < 110, "search: snippet around the match: " + snip);
        var many = new Workspace { Collections = { new RequestCollection { Name = "Big", Items = Enumerable.Range(1, 200).Select(i => Node.Request("Item " + i, new RequestSpec())).ToList() } } };
        var m = Search.Run("item", many, Array.Empty<HistoryItem>());
        Check(m.Hits.Count == Search.PerSection && m.Totals[Search.Section.Requests] == 200, $"search: {Search.PerSection} per section, total counted");
        var huge = new Workspace();
        for (int c = 1; c <= 30; c++)
            huge.Collections.Add(new RequestCollection
            {
                Name = "C" + c,
                Items = Enumerable.Range(1, 400).Select(i =>
                {
                    var sp = new RequestSpec { Url = $"https://api.example/v{c}/items/{i}" };
                    sp.Body.Mode = BodyMode.raw; sp.Body.Raw = string.Concat(Enumerable.Repeat($"{{\"k\":{i}}}", 50));
                    return Node.Request($"Request {c}-{i}", sp);
                }).ToList(),
            });
        var hist = Enumerable.Range(1, 2000).Select(i => new HistoryItem
        {
            Name = "H" + i,
            Execution = new Execution { Response = new HttpResult { Status = 200, Body = Encoding.UTF8.GetBytes(string.Concat(Enumerable.Repeat($"{{\"id\":{i}}}", 200))), DurationMs = 1 } },
        }).ToList();
        var sw = Stopwatch.StartNew();
        Search.Run("zzz-not-there", huge, hist);
        Console.WriteLine($"  search over 12 000 requests + 2000 history bodies: {sw.ElapsedMilliseconds} ms");
        Check(sw.ElapsedMilliseconds < 1500, $"search: big workspace searched quickly ({sw.ElapsedMilliseconds} ms)");
        var calls = 0;
        Check(Search.Run("item", huge, hist, () => ++calls > 3).IsEmpty, "search: can be cancelled");

        // MARK: Response diff
        static HttpResult Mk(int status, string body, params Header[] headers) => new() { Status = status, Headers = headers.ToList(), Body = Encoding.UTF8.GetBytes(body), DurationMs = 1 };
        var a = Mk(200, "{\"id\":1,\"status\":\"pending\",\"items\":[{\"amount\":100},{\"amount\":200}],\"meta\":{\"page\":1},\"flag\":true,\"note\":null}",
            new("Content-Type", "application/json"), new("Date", "Mon"), new("X-Version", "1"));
        var bb = Mk(201, "{\"id\":1,\"status\":\"approved\",\"items\":[{\"amount\":100},{\"amount\":250},{\"amount\":5}],\"meta\":{},\"flag\":1,\"note\":null,\"new\":\"x\"}",
            new("content-type", "application/json"), new("Date", "Tue"), new("X-Version", "2"), new("X-New", "y"));
        var d = ResponseDiff.Compare(a, bb);
        Check(d.Status is { Old: 200, New: 201 }, "diff: status change");
        Check(d.Headers.Select(x => x.Path).SequenceEqual(new[] { "X-New", "X-Version" }) && d.Headers[1].Old == "1" && d.Headers[1].New == "2",
            "diff: headers compared case-insensitively, Date left out: " + string.Join(",", d.Headers.Select(x => x.Path)));
        Check(ResponseDiff.Compare(a, bb, allHeaders: true).Headers.Any(x => x.Path == "Date"), "diff: all headers when asked");
        var f = (d.Fields ?? new()).ToDictionary(x => x.Path);
        Check(f.TryGetValue("$.status", out var st) && st.Kind == ResponseDiff.Kind.Changed && st.Old == "\"pending\"" && st.New == "\"approved\"", "diff: changed field with old and new");
        Check(f.TryGetValue("$.items[1].amount", out var am) && am.New == "250" && f.TryGetValue("$.items[2]", out var it2) && it2.Kind == ResponseDiff.Kind.Added, "diff: array items by index");
        Check(f.TryGetValue("$.meta.page", out var mp) && mp.Kind == ResponseDiff.Kind.Removed && f.TryGetValue("$.new", out var nw) && nw.Kind == ResponseDiff.Kind.Added, "diff: removed and added keys");
        Check(f.TryGetValue("$.flag", out var fl) && fl.Old == "true" && fl.New == "1", "diff: true and 1 are different");
        Check(!f.ContainsKey("$.id") && !f.ContainsKey("$.note") && !f.ContainsKey("$.items[0].amount"), "diff: equal fields not listed");
        var odd = ResponseDiff.Json(System.Text.Json.JsonDocument.Parse("{\"a b\":1,\"2x\":1}").RootElement, System.Text.Json.JsonDocument.Parse("{\"a b\":2,\"2x\":2}").RootElement);
        Check(odd.Select(x => x.Path).SequenceEqual(new[] { "$[\"2x\"]", "$[\"a b\"]" }), "diff: odd keys bracketed: " + string.Join(",", odd.Select(x => x.Path)));
        Check(d.Lines.Any(l => l.Op == ResponseDiff.Op.Removed && l.Text.Contains("pending")) && d.Lines.Any(l => l.Op == ResponseDiff.Op.Added && l.Text.Contains("approved")), "diff: pretty JSON lines");
        var same = ResponseDiff.Compare(a, Mk(200, "{\"note\":null,\"flag\":true,\"meta\":{\"page\":1},\"items\":[{\"amount\":100},{\"amount\":200}],\"status\":\"pending\",\"id\":1}",
            new("Content-Type", "application/json"), new("Date", "Wed"), new("X-Version", "1")));
        Check(same.Identical, "diff: key order and Date don't matter");
        var t = ResponseDiff.Compare(Mk(200, "one\ntwo\nthree"), Mk(200, "one\n2\nthree\nfour"));
        Check(t.Fields == null && t.Lines.Select(l => l.Op).SequenceEqual(new[] { ResponseDiff.Op.Same, ResponseDiff.Op.Removed, ResponseDiff.Op.Added, ResponseDiff.Op.Same, ResponseDiff.Op.Added }),
            "diff: text by lines: " + string.Join(",", t.Lines.Select(l => l.Op)));
        Check(t.Lines[^1].NewNumber == 4 && t.Lines[1].OldNumber == 2, "diff: line numbers on both sides");
        var x2 = ResponseDiff.Compare(Mk(200, "<a><b>1</b></a>"), Mk(200, "<a><b>2</b></a>"));
        Check(x2.Lines.Any(l => l.Op == ResponseDiff.Op.Added && l.Text.Contains("<b>2</b>")), "diff: XML pretty-printed before comparing");
        Check(ResponseDiff.Compare(Mk(204, ""), Mk(204, "")).Identical, "diff: two empty bodies");
        var big1 = string.Join("\n", Enumerable.Range(1, 30_000).Select(i => "line " + i));
        sw.Restart();
        var bd = ResponseDiff.Compare(Mk(200, big1), Mk(200, big1 + "\nmore"));
        Check(bd.LinesTooLarge && !bd.Identical && sw.Elapsed.TotalSeconds < 2, "diff: huge text is not compared line by line");
        var mid1 = string.Join("\n", Enumerable.Range(1, 5000).Select(i => $"{{\"n\": {i}}}"));
        sw.Restart();
        var md = ResponseDiff.Compare(Mk(200, mid1), Mk(200, mid1.Replace("\"n\": 2500}", "\"n\": -1}")));
        Console.WriteLine($"  diff of two 5000-line bodies: {sw.ElapsedMilliseconds} ms");
        Check(sw.ElapsedMilliseconds < 1000 && md.Lines.Count(l => l.Op != ResponseDiff.Op.Same) == 2, $"diff: 5000 lines quickly ({sw.ElapsedMilliseconds} ms)");
        // Myers: many scattered edits come out minimal and in order
        var oldL = Enumerable.Range(0, 300).Select(i => "L" + i).ToList();
        var newL = oldL.Where((_, i) => i % 7 != 0).Select((s, i) => i % 11 == 0 ? s + "!" : s).ToList();
        var ld = ResponseDiff.Lines(oldL, newL);
        var rebuiltOld = ld.Where(l => l.Op != ResponseDiff.Op.Added).Select(l => l.Text).ToList();
        var rebuiltNew = ld.Where(l => l.Op != ResponseDiff.Op.Removed).Select(l => l.Text).ToList();
        Check(rebuiltOld.SequenceEqual(oldL) && rebuiltNew.SequenceEqual(newL), "diff: the line diff rebuilds both sides exactly");
    }
}
