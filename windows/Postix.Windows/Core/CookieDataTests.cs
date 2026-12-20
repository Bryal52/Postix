using System.Text;
using System.Text.Json;

namespace Postix.Core;

/// pm.cookies and the cookie jar; Runner data files (CSV / JSON) and pm.iterationData — as on the Mac.
public static partial class SelfTest
{
    static async Task CookieAndDataTests(string b)
    {
        CookieJarTests();
        await CookieRunTests(b);
        RunDataTests();
        await RunDataRunTests(b);
    }

    static void CookieJarTests()
    {
        var now = DateTimeOffset.UtcNow;
        var u = new Uri("https://api.bank.test/v1/pay");
        var jar = new CookieJar();
        jar.Store([new("Set-Cookie", "sid=abc; Path=/; HttpOnly"), new("Set-Cookie", "theme=dark; Domain=bank.test; Path=/v1"),
                   new("Set-Cookie", "evil=1; Domain=other.test"), new("Set-Cookie", "sec=s; Secure"), new("Set-Cookie", "gone=x; Max-Age=0")], u, now);
        Check(jar.All().Select(c => c.Name).OrderBy(x => x).SequenceEqual(new[] { "sec", "sid", "theme" }), "cookies: stored; a cookie for another site and an expired one are refused: " + string.Join(",", jar.All().Select(c => c.Name)));
        Check(jar.Header(u) == "theme=dark; sec=s; sid=abc", "cookies: Cookie header, longest path first (sec has the default path /v1): " + jar.Header(u));
        Check(jar.Header(new Uri("https://www.bank.test/v1/x")) == "theme=dark", "cookies: Domain cookie goes to subdomains, host-only ones don't");
        Check(jar.Header(new Uri("http://api.bank.test/v1/pay"))?.Contains("sec=") == false, "cookies: Secure only over https");
        Check(jar.Header(new Uri("https://api.bank.test/other")) == "sid=abc", "cookies: path rule: " + jar.Header(new Uri("https://api.bank.test/other")));
        jar.Store([new("Set-Cookie", "sid=new; Path=/")], u, now);
        Check(jar.CookiesFor(u).Single(c => c.Name == "sid").Value == "new", "cookies: the same name/domain/path replaces");
        jar.Store([new("Set-Cookie", "sid=; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/")], u, now);
        Check(!jar.All().Any(c => c.Name == "sid"), "cookies: an expiry in the past deletes");
        Check(CookieJar.Parse("a=1; Max-Age=60; Expires=Thu, 01 Jan 1970 00:00:00 GMT", u, now)?.Expires > now, "cookies: Max-Age wins over Expires");
        Check(CookieJar.Parse("p=1", new Uri("https://h.test/a/b/c"), now)?.Path == "/a/b", "cookies: default path is the request's directory");

        // Persisted: sealed when encryption is on, plain otherwise; values never in the log
        var dir = Path.Combine(Path.GetTempPath(), "postix-cookies-" + Guid.NewGuid());
        Directory.CreateDirectory(dir);
        try
        {
            var file = Path.Combine(dir, "cookies.json");
            var box = new AesFileBox(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
            var sealedJar = new CookieJar(file, box, () => true);
            sealedJar.Set(u, "token", "TOPSECRET-777");
            var bytes = File.ReadAllBytes(file);
            Check(Sealed.IsSealed(bytes) && !Encoding.UTF8.GetString(bytes).Contains("TOPSECRET"), "cookies: the jar file is encrypted when data encryption is on");
            Check(new CookieJar(file, box, () => true).Header(u) == "token=TOPSECRET-777", "cookies: kept between launches");
            var plain = new CookieJar(Path.Combine(dir, "plain.json"), box, () => false);
            plain.Set(u, "a", "b");
            Check(!Sealed.IsSealed(File.ReadAllBytes(Path.Combine(dir, "plain.json"))), "cookies: plain JSON when encryption is off");
            var wrong = new CookieJar(file, new AesFileBox(new byte[32]), () => true);
            Check(wrong.All().Count == 0 && !File.Exists(file) && Directory.GetFiles(dir, "cookies-unreadable-*").Length == 1, "cookies: an unreadable jar is set aside, not overwritten");
        }
        finally { try { Directory.Delete(dir, true); } catch { } }
    }

    static async Task CookieRunTests(string b)
    {
        var jar = new CookieJar();
        var store = new VariableStore();
        // A response sets a cookie; the next request sends it back (the test server echoes request headers)
        var set = new RequestSpec { Url = b + "/setcookie" };
        var ex1 = await RequestRunner.Run(new RunInput { Spec = set, Cookies = jar }, store, default);
        Check(ex1.Response?.Status == 200 && jar.Header(new Uri(b + "/")) == "sid=s1", "cookies: Set-Cookie from a response is kept: " + (jar.Header(new Uri(b + "/")) ?? "none"));
        var echo = new RequestSpec { Url = b + "/echo" };
        var ex2 = await RequestRunner.Run(new RunInput { Spec = echo, Cookies = jar }, store, default);
        Check(ex2.Sent?.Headers.Any(h => h.Name == "Cookie" && h.Value == "sid=s1") == true && ex2.Response?.Text.Contains("sid=s1") == true, "cookies: sent back on the next request");
        var own = new RequestSpec { Url = b + "/echo", Headers = { new KV("Cookie", "mine=1") } };
        var ex3 = await RequestRunner.Run(new RunInput { Spec = own, Cookies = jar }, store, default);
        Check(ex3.Sent?.Headers.Count(h => h.Name.Equals("Cookie", StringComparison.OrdinalIgnoreCase)) == 1 && ex3.Sent.Headers.Any(h => h.Value == "mine=1"), "cookies: a Cookie header you set wins");

        // pm.cookies and pm.cookies.jar()
        var script = new Scripts
        {
            Post = """
                pm.environment.set('one', pm.cookies.get('sid'));
                pm.environment.set('has', String(pm.cookies.has('sid')));
                pm.environment.set('obj', JSON.stringify(pm.cookies.toObject()));
                const jar = pm.cookies.jar();
                jar.set(pm.request.url.toString(), 'flag', 'on', (e) => {
                  jar.get(pm.request.url.toString(), 'flag', (e2, v) => pm.environment.set('flag', v));
                  jar.getAll(pm.request.url.toString(), (e3, all) => pm.environment.set('count', String(all.length)));
                  jar.unset(pm.request.url.toString(), 'flag', () => jar.get(pm.request.url.toString(), 'flag', (e4, v2) => pm.environment.set('after', String(v2))));
                });
                """,
        };
        var ex4 = await RequestRunner.Run(new RunInput { Spec = echo, Scripts = { script }, Cookies = jar }, store, default);
        Check(ex4.ScriptError == null && store.Get(VarScope.environment, "one") == "s1" && store.Get(VarScope.environment, "has") == "true"
              && store.Get(VarScope.environment, "obj") == "{\"sid\":\"s1\"}", "cookies: pm.cookies get/has/toObject: " + (ex4.ScriptError ?? store.Get(VarScope.environment, "obj")));
        Check(store.Get(VarScope.environment, "flag") == "on" && store.Get(VarScope.environment, "count") == "2" && store.Get(VarScope.environment, "after") == "undefined",
            $"cookies: jar set/get/getAll/unset: {store.Get(VarScope.environment, "flag")} {store.Get(VarScope.environment, "count")} {store.Get(VarScope.environment, "after")}");
        var noJar = ScriptRunner.Run(false, "pm.cookies.jar().getAll('http://x.test', (e) => pm.environment.set('err', e ? e.message : 'none'));",
            ScriptRequest.From(echo), null, new(), store, new());
        Check(store.Get(VarScope.environment, "err") == "Cookie jar is not available here", "cookies: without a jar the callback says why");
    }

    static void RunDataTests()
    {
        var csv = RunData.FromCsv("\uFEFFcard,amount,note\r\n8600 1111,100,\"plain\"\r\n8600 2222,\"1,5\",\"say \"\"hi\"\"\nline 2\"\r\n");
        Check(csv.Columns.SequenceEqual(new[] { "card", "amount", "note" }) && csv.Rows.Count == 2, "data: CSV header and rows (BOM, CRLF)");
        var t2 = RunData.Text(csv.Rows[1]);
        Check(t2["amount"] == "1,5" && t2["note"] == "say \"hi\"\nline 2", "data: quoted commas, \"\" escapes and line breaks inside quotes");
        Check(Throws(() => RunData.FromCsv("a,b\n\"open,1\n")), "data: an unclosed quote is an error");
        Check(RunData.FromCsv("a,b\n1\n").Rows[0]["b"].GetString() == "", "data: missing fields are empty");
        var json = RunData.FromJson("[{\"user\":\"ann\",\"n\":1,\"vip\":true},{\"user\":\"bob\",\"extra\":{\"x\":1}}]");
        Check(json.Columns.SequenceEqual(new[] { "user", "n", "vip", "extra" }) && json.Rows[0]["n"].GetInt32() == 1 && json.Rows[0]["vip"].GetBoolean(), "data: JSON keeps types");
        Check(RunData.Text(json.Rows[1])["extra"] == "{\"x\":1}", "data: objects become JSON text for {{variables}}");
        Check(Throws(() => RunData.FromJson("{\"a\":1}")) && Throws(() => RunData.FromJson("[1,2]")), "data: JSON must be an array of objects");
        Check(json.Row(5)?["user"].GetString() == "bob", "data: past the last row the last row repeats");
    }

    static async Task RunDataRunTests(string b)
    {
        var data = RunData.FromCsv("who,amount\nann,100\nbob,200\ncat,300\n");
        var spec = new RequestSpec { Url = b + "/echo?who={{who}}&amount={{amount}}" };
        var script = new Scripts
        {
            Pre = "pm.environment.set('pre' + pm.info.iteration, pm.iterationData.get('who') + ':' + pm.info.iterationCount);",
            Post = "pm.test('row', () => pm.expect(pm.iterationData.toObject().who).to.eql(pm.variables.get('who')));",
        };
        var ws = new Workspace();
        var c = new RequestCollection { Name = "D", Variables = { new KV("who", "collection-value") } };
        var n = Node.Request("Pay", spec, script);
        c.Items.Add(n);
        ws.Collections.Add(c);
        var store = new VariableStore(new() { ["amount"] = "env-amount" }, c.VariableValues(), new());
        var run = new CollectionRun();
        await run.Run(ws, c, [n], 3, 0, store, default, data, new CookieJar());
        var urls = run.Rows.Select(r => r.Execution.Sent?.Url ?? "").ToList();
        Check(run.Rows.Count == 3 && urls[0].EndsWith("who=ann&amount=100") && urls[2].EndsWith("who=cat&amount=300"),
            "data: each iteration sends its row; data beats environment and collection: " + string.Join(" | ", urls));
        Check(store.Get(VarScope.environment, "pre0") == "ann:3" && store.Get(VarScope.environment, "pre2") == "cat:3", "data: pm.iterationData and pm.info.iteration / iterationCount");
        Check(run.Rows.All(r => r.Execution.Passed == 1) && run.Rows[1].Data?.Contains("who=bob") == true, "data: scripts see the row; the row is shown");
        var local = new RunInput { Spec = spec, Data = new() { ["who"] = "data" }, Locals = new() { ["who"] = "local" }, Cookies = new CookieJar() };
        var ex = await RequestRunner.Run(local, new VariableStore(), default);
        Check(ex.Sent?.Url.Contains("who=local") == true, "data: local variables beat the data row");
    }
}
