using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Jint;
using Jint.Native;
using Jint.Runtime;

namespace Postix.Core;

public sealed class ScriptRequest
{
    public string Url { get; set; } = "";
    public string Method { get; set; } = "GET";
    public List<Header> Headers { get; set; } = new();
    public string? Body { get; set; }

    public static ScriptRequest From(RequestSpec s) => new()
    {
        Url = s.Url, Method = s.Method,
        Headers = s.Headers.Where(h => h.Enabled && h.Key.Length > 0).Select(h => new Header(h.Key, h.Value)).ToList(),
        Body = s.Body.Mode == BodyMode.raw ? s.Body.Raw : null,
    };

    /// Puts what a Pre-request script changed back into a copy of the request.
    public void ApplyTo(RequestSpec s, ScriptRequest original)
    {
        s.Url = Url;
        s.Method = Method.Trim().Length == 0 ? s.Method : Method.ToUpperInvariant();
        if (!SameHeaders(Headers, original.Headers)) s.Headers = Headers.Select(h => new KV(h.Name, h.Value)).ToList();
        if (Body != original.Body && Body != null)
        {
            if (s.Body.Mode != BodyMode.raw) { s.Body.Mode = BodyMode.raw; s.Body.Language = RawLanguage.text; }
            s.Body.Raw = Body;
        }
    }
    static bool SameHeaders(List<Header> a, List<Header> b) => a.Count == b.Count && a.Zip(b).All(p => p.First.Name == p.Second.Name && p.First.Value == p.Second.Value);
}

public sealed class ScriptResponse
{
    public int Code { get; set; }
    public string Status { get; set; } = "";
    public List<Header> Headers { get; set; } = new();
    public string Body { get; set; } = "";
    public double ResponseTime { get; set; }
    public static ScriptResponse From(HttpResult r) => new() { Code = r.Status, Status = r.Reason.Length > 0 ? r.Reason : Http.Reason(r.Status), Headers = r.Headers, Body = r.Text, ResponseTime = r.DurationMs };
}

public sealed class TestResult
{
    public string Name { get; set; } = "";
    public bool Passed { get; set; }
    public string? Error { get; set; }
    public bool Skipped { get; set; }
}

public sealed class ScriptOutcome
{
    public ScriptRequest? Request { get; set; }
    public Dictionary<string, string> Locals { get; set; } = new();
    public bool Skip { get; set; }
    public string? Error { get; set; }
    public List<TestResult> Tests { get; set; } = new();
    public List<string> Logs { get; set; } = new();
    /// Set by pm.visualizer.set in this script.
    public Visualization? Visualization { get; set; }
    /// pm.visualizer.clear() was the last visualizer call.
    public bool VisualizationCleared { get; set; }
}

/// IterationData: the Runner's data row as a JSON object (pm.iterationData), null outside a data run.
public sealed record ScriptContext(string? RequestName = null, string? EnvironmentName = null, int Iteration = 0, int IterationCount = 1, string? IterationData = null);

/// Runs Postman-style scripts (pm API) in Jint. A script may compute for TimeLimit (waiting for pm.sendRequest
/// doesn't count); it can't touch files or the network except through pm.sendRequest (http/https only).
public static class ScriptRunner
{
    public static TimeSpan TimeLimit = TimeSpan.FromSeconds(30);

    public static ScriptOutcome Run(bool pre, string code, ScriptRequest request, ScriptResponse? response,
                                    Dictionary<string, string> locals, VariableStore store, ScriptContext ctx, CancellationToken cancel = default,
                                    CookieJar? cookies = null)
    {
        var outcome = new ScriptOutcome { Locals = new(locals) };
        if (string.IsNullOrWhiteSpace(code)) { outcome.Request = request; return outcome; }
        code = code.Replace('“', '"').Replace('”', '"').Replace('‘', '\'').Replace('’', '\'');

        var watch = Stopwatch.StartNew();
        long waitedTicks = 0, waitingSince = 0;
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        bool timedOut = false;
        using var timer = new Timer(_ =>
        {
            var since = Interlocked.Read(ref waitingSince);
            var waitingNow = since > 0 ? watch.Elapsed.Ticks - since : 0;
            if (watch.Elapsed - TimeSpan.FromTicks(Interlocked.Read(ref waitedTicks) + waitingNow) > TimeLimit) { timedOut = true; cts.Cancel(); }
        }, null, 100, 100);

        // Time spent waiting for pm.sendRequest is not script time
        var native = new Native(store, outcome.Logs, waiting =>
        {
            if (waiting) Interlocked.Exchange(ref waitingSince, Math.Max(1, watch.Elapsed.Ticks));
            else { var since = Interlocked.Exchange(ref waitingSince, 0); if (since > 0) Interlocked.Add(ref waitedTicks, watch.Elapsed.Ticks - since); }
        }, cts.Token) { Jar = cookies };
        var engine = new Engine(o => o.CancellationToken(cts.Token).LimitMemory(512L << 20).LimitRecursion(2000).Strict(false));
        engine.SetValue("__native", native);
        try
        {
            engine.Execute(Prelude);
            var input = new
            {
                kind = pre ? "prerequest" : "test",
                request, response, locals, requestName = ctx.RequestName, environmentName = ctx.EnvironmentName,
                iteration = ctx.Iteration, iterationCount = ctx.IterationCount, requestId = Guid.NewGuid().ToString(), iterationData = ctx.IterationData,
            };
            engine.Invoke("__begin", JsonSerializer.Serialize(input, Json.Compact));
            try { engine.Execute("__compiled = async function(pm, console, tests, postman, request, responseBody, responseCode, responseTime, responseHeaders, environment, globals, iteration, setTimeout, clearTimeout, require) {\n" + code + "\n}"); }
            catch (Exception e) when (!timedOut)
            {
                outcome.Error = (pre ? "Pre-request" : "Post-response") + " script: " + e.Message;
                outcome.Request = request;
                return outcome;
            }
            engine.Invoke("__run");
            for (int guard = 0; guard < 10_000; guard++)
            {
                engine.Advanced.ProcessTasks();
                if (!engine.Invoke("__runTimer").AsBoolean()) break;
            }
            engine.Advanced.ProcessTasks();
            var raw = engine.Invoke("__end").AsString();
            using var doc = JsonDocument.Parse(raw);
            var root = doc.RootElement;
            outcome.Request = root.GetProperty("request").Deserialize<ScriptRequest>(Json.Options);
            outcome.Locals = root.GetProperty("locals").Deserialize<Dictionary<string, string>>(Json.Options) ?? new();
            outcome.Skip = root.GetProperty("skip").GetBoolean();
            outcome.Tests = root.GetProperty("tests").Deserialize<List<TestResult>>(Json.Options) ?? new();
            if (root.TryGetProperty("error", out var err) && err.ValueKind == JsonValueKind.String) outcome.Error = err.GetString();
            // vis: absent = not touched, null = pm.visualizer.clear(), object = set (rendered by the same renderer as the Mac)
            if (root.TryGetProperty("vis", out var vis))
            {
                if (vis.ValueKind == JsonValueKind.Object)
                    outcome.Visualization = Visualizer.Render(vis.GetProperty("template").GetString() ?? "", vis.GetProperty("data").GetString() ?? "null");
                else if (vis.ValueKind == JsonValueKind.Null) outcome.VisualizationCleared = true;
            }
        }
        catch (Exception e) when (timedOut)
        {
            _ = e;
            outcome.Error = $"The {(pre ? "Pre-request" : "Post-response")} script ran longer than {TimeLimit.TotalSeconds:0} s and was stopped (an endless loop?)";
        }
        catch (ExecutionCanceledException) { outcome.Error = "Cancelled"; }
        catch (JavaScriptException e) { outcome.Error = e.Message; }
        catch (MemoryLimitExceededException) { outcome.Error = "The script used too much memory and was stopped"; }
        catch (RecursionDepthOverflowException) { outcome.Error = "The script went too deep (endless recursion?) and was stopped"; }
        catch (Exception e) { outcome.Error = e.Message; }
        outcome.Request ??= request;
        return outcome;
    }

    /// Called from JavaScript as __native.*
    public sealed class Native
    {
        readonly VariableStore store;
        readonly List<string> logs;
        readonly Action<bool> waiting;
        readonly CancellationToken cancel;
        internal Native(VariableStore store, List<string> logs, Action<bool> waiting, CancellationToken cancel)
        { this.store = store; this.logs = logs; this.waiting = waiting; this.cancel = cancel; }

        static VarScope Scope(string s) => s switch { "collection" => VarScope.collection, "globals" => VarScope.globals, _ => VarScope.environment };
        public void log(string level, string text) { lock (logs) if (logs.Count < 500) logs.Add(level == "log" ? text : $"[{level}] {text}"); }
        public string? varGet(string scope, string key) => store.Get(Scope(scope), key);
        public void varSet(string scope, string key, string value) => store.Set(Scope(scope), key, value);
        public void varUnset(string scope, string key) => store.Unset(Scope(scope), key);
        public void varClear(string scope) => store.Clear(Scope(scope));

        /// pm.cookies.jar(): the run's cookie jar (null outside a run). Values never go to the log.
        internal CookieJar? Jar { get; set; }
        static Uri? CookieUrl(string u) => Uri.TryCreate(u.Contains("://") ? u : "http://" + u, UriKind.Absolute, out var x) && x.Host.Length > 0 ? x : null;
        /// JSON list of {name, value, domain, path, …} for `url`; "null" when there's no jar.
        public string cookieAll(string url) => Jar == null ? "null" : CookieUrl(url) is { } u
            ? JsonSerializer.Serialize(Jar.CookiesFor(u).Select(c => new { name = c.Name, value = c.Value, domain = c.Domain, path = c.Path, secure = c.Secure, httpOnly = c.HttpOnly, expires = c.Expires?.ToString("o") }))
            : "[]";
        public string cookieSet(string url, string name, string value, string optsJson)
        {
            if (Jar == null) return "Cookie jar is not available here";
            if (CookieUrl(url) is not { } u) return "Invalid URL for the cookie: " + url;
            if (name.Length == 0) return "A cookie needs a name";
            string path = "/"; DateTimeOffset? expires = null; bool secure = false, httpOnly = false;
            try
            {
                using var o = JsonDocument.Parse(optsJson);
                if (o.RootElement.ValueKind == JsonValueKind.Object)
                {
                    if (o.RootElement.TryGetProperty("path", out var p) && p.ValueKind == JsonValueKind.String) path = p.GetString() ?? "/";
                    if (o.RootElement.TryGetProperty("secure", out var s) && s.ValueKind == JsonValueKind.True) secure = true;
                    if (o.RootElement.TryGetProperty("httpOnly", out var h) && h.ValueKind == JsonValueKind.True) httpOnly = true;
                    if (o.RootElement.TryGetProperty("expires", out var e) && e.ValueKind == JsonValueKind.String && DateTimeOffset.TryParse(e.GetString(), out var ed)) expires = ed;
                }
            }
            catch { }
            Jar.Set(u, name, value, path, expires, secure, httpOnly);
            return "";
        }
        public string cookieUnset(string url, string name) { if (Jar == null) return "Cookie jar is not available here"; if (CookieUrl(url) is { } u) Jar.Unset(u, name); return ""; }
        public string cookieClear(string url) { if (Jar == null) return "Cookie jar is not available here"; if (CookieUrl(url) is { } u) Jar.Clear(u); return ""; }
        public string varAll(string scope) => JsonSerializer.Serialize(store.All(Scope(scope)));
        public string? lookup(string key) => store.Lookup(key);
        public string replaceIn(string text, string localsJson) => store.ReplaceIn(text, JsonSerializer.Deserialize<Dictionary<string, string>>(localsJson));
        public string uuid() => Guid.NewGuid().ToString();
        public string utf8ToHex(string s) => Convert.ToHexStringLower(Encoding.UTF8.GetBytes(s));
        public string hexToUtf8(string h) => Encoding.UTF8.GetString(Unhex(h));
        public string latin1ToHex(string s) => Convert.ToHexStringLower(Encoding.Latin1.GetBytes(s));
        public string hexToLatin1(string h) => Encoding.Latin1.GetString(Unhex(h));
        public string hexToBase64(string h) => Convert.ToBase64String(Unhex(h));
        public string base64ToHex(string b)
        {
            var s = b.Replace('-', '+').Replace('_', '/');
            while (s.Length % 4 != 0) s += "=";
            try { return Convert.ToHexStringLower(Convert.FromBase64String(s)); } catch { return ""; }
        }
        public string digest(string alg, string hex)
        {
            var d = Unhex(hex);
            return Convert.ToHexStringLower(alg switch { "MD5" => MD5.HashData(d), "SHA1" => SHA1.HashData(d), "SHA384" => SHA384.HashData(d), "SHA512" => SHA512.HashData(d), _ => SHA256.HashData(d) });
        }
        public string hmac(string alg, string msgHex, string keyHex)
        {
            var m = Unhex(msgHex); var k = Unhex(keyHex);
            return Convert.ToHexStringLower(alg switch { "MD5" => HMACMD5.HashData(k, m), "SHA1" => HMACSHA1.HashData(k, m), "SHA384" => HMACSHA384.HashData(k, m), "SHA512" => HMACSHA512.HashData(k, m), _ => HMACSHA256.HashData(k, m) });
        }
        static byte[] Unhex(string h)
        {
            var clean = new string(h.Where(Uri.IsHexDigit).ToArray());
            if (clean.Length % 2 == 1) clean = clean[..^1];
            return Convert.FromHexString(clean);
        }

        /// pm.sendRequest: synchronous for the script, so its callback runs before the script ends.
        public string sendRequest(string specJson, string localsJson)
        {
            static string Fail(string m) => JsonSerializer.Serialize(new { error = m });
            try
            {
                using var doc = JsonDocument.Parse(specJson);
                var r = doc.RootElement;
                var locals = JsonSerializer.Deserialize<Dictionary<string, string>>(localsJson);
                var spec = new RequestSpec
                {
                    Url = r.GetProperty("url").GetString() ?? "",
                    Method = r.TryGetProperty("method", out var m) ? m.GetString() ?? "GET" : "GET",
                };
                spec.Settings.FollowRedirects = true;
                if (r.TryGetProperty("headers", out var hs))
                    foreach (var h in hs.EnumerateArray()) spec.Headers.Add(new(h.GetProperty("name").GetString() ?? "", h.GetProperty("value").GetString() ?? ""));
                if (r.TryGetProperty("body", out var b) && b.ValueKind == JsonValueKind.String) { spec.Body.Mode = BodyMode.raw; spec.Body.Language = RawLanguage.text; spec.Body.Raw = b.GetString() ?? ""; }
                var req = Http.Resolve(spec, t => store.ReplaceIn(t, locals));
                waiting(true);
                try
                {
                    var res = Http.Send(req, cancel).GetAwaiter().GetResult();
                    return JsonSerializer.Serialize(ScriptResponse.From(res), Json.Compact);
                }
                finally { waiting(false); }
            }
            catch (Exception e) { return Fail(e.Message); }
        }
    }

    const string Prelude = """
(function (G) {
  const N = __native;
  let st = null;
  const str = v => (v === undefined || v === null) ? '' : (typeof v === 'object' ? JSON.stringify(v) : String(v));
  const fmt = v => { try { return typeof v === 'string' ? "'" + v + "'" : (v === undefined ? 'undefined' : JSON.stringify(v)); } catch (e) { return String(v); } };
  const sortKeys = v => Array.isArray(v) ? v.map(sortKeys) : (v && typeof v === 'object') ? Object.keys(v).sort().reduce((o, k) => (o[k] = sortKeys(v[k]), o), {}) : v;
  const deepEq = (a, b) => { try { return JSON.stringify(sortKeys(a)) === JSON.stringify(sortKeys(b)); } catch (e) { return a === b; } };
  const typeOf = v => v === null ? 'null' : Array.isArray(v) ? 'array' : v instanceof RegExp ? 'regexp' : v instanceof Date ? 'date' : typeof v;
  function AssertionError(m) { const e = new Error(m); e.name = 'AssertionError'; return e; }

  // CryptoJS subset: word arrays carry hex
  const wa = hex => ({ __wa: true, hex, sigBytes: hex.length / 2, toString(enc) { return (enc || CryptoJS.enc.Hex).stringify(this); } });
  const toHex = x => (x && x.__wa) ? x.hex : N.utf8ToHex(String(x));
  const CryptoJS = { enc: {
    Hex: { stringify: w => w.hex, parse: h => wa(String(h).toLowerCase()) },
    Base64: { stringify: w => N.hexToBase64(w.hex), parse: b => wa(N.base64ToHex(String(b))) },
    Utf8: { stringify: w => N.hexToUtf8(w.hex), parse: s => wa(N.utf8ToHex(String(s))) },
    Latin1: { stringify: w => N.hexToLatin1(w.hex), parse: s => wa(N.latin1ToHex(String(s))) } } };
  for (const a of ['MD5', 'SHA1', 'SHA256', 'SHA384', 'SHA512']) {
    CryptoJS[a] = m => wa(N.digest(a, toHex(m)));
    CryptoJS['Hmac' + a] = (m, k) => wa(N.hmac(a, toHex(m), toHex(k)));
  }
  G.CryptoJS = CryptoJS;
  G.btoa = s => N.hexToBase64(N.latin1ToHex(String(s)));
  G.atob = b => N.hexToLatin1(N.base64ToHex(String(b)));
  // ---------- xml2Json (Postman's legacy helper; xml2js style: attributes in $, text in _, repeated elements as arrays) ----------
  G.xml2Json = function (xml) {
    const s = String(xml === undefined || xml === null ? '' : xml);
    let i = 0;
    const ent = t => t.replace(/&(lt|gt|amp|quot|apos|#\d+|#x[0-9a-fA-F]+);/g, (m, e) =>
      e === 'lt' ? '<' : e === 'gt' ? '>' : e === 'amp' ? '&' : e === 'quot' ? '"' : e === 'apos' ? "'" :
      e[1] === 'x' ? String.fromCodePoint(parseInt(e.slice(2), 16)) : String.fromCodePoint(parseInt(e.slice(1), 10)));
    const fail = m => { throw new Error('xml2Json: ' + m); };
    const past = (mark, from) => { const e = s.indexOf(mark, from); if (e < 0) fail('"' + mark + '" missing'); return e + mark.length; };
    const nameAt = j => { const m = /^<([^\s\/>!?]+)/.exec(s.slice(j, j + 300)); return m ? m[1] : null; };
    function misc() {
      for (;;) {
        while (i < s.length && /\s/.test(s[i])) i++;
        if (s.startsWith('<?', i)) i = past('?>', i);
        else if (s.startsWith('<!--', i)) i = past('-->', i);
        else if (s.startsWith('<!', i)) i = past('>', i);
        else return;
      }
    }
    function element() {
      const name = nameAt(i);
      if (!name) fail('an element was expected at ' + i);
      i += 1 + name.length;
      const attrs = {}; let hasAttrs = false;
      const re = /\s*([^\s=\/>]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/y;
      for (;;) {
        re.lastIndex = i; const a = re.exec(s);
        if (!a) break;
        attrs[a[1]] = ent(a[2] !== undefined ? a[2] : a[3]); hasAttrs = true; i = re.lastIndex;
      }
      while (i < s.length && /\s/.test(s[i])) i++;
      if (s.startsWith('/>', i)) { i += 2; return hasAttrs ? { $: attrs } : ''; }
      if (s[i] !== '>') fail('<' + name + '> is broken');
      i++;
      const kids = {}; let hasKids = false; let text = '';
      for (;;) {
        if (i >= s.length) fail('<' + name + '> is not closed');
        if (s.startsWith('</', i)) {
          const e = past('>', i);
          if (s.slice(i + 2, e - 1).trim() !== name) fail('</' + s.slice(i + 2, e - 1).trim() + '> closes <' + name + '>');
          i = e; break;
        }
        if (s.startsWith('<!--', i)) { i = past('-->', i); continue; }
        if (s.startsWith('<![CDATA[', i)) { const e = past(']]>', i); text += s.slice(i + 9, e - 3); i = e; continue; }
        if (s.startsWith('<?', i)) { i = past('?>', i); continue; }
        if (s[i] === '<') {
          const n = nameAt(i); const v = element(); hasKids = true;
          if (!(n in kids)) kids[n] = v;
          else if (Array.isArray(kids[n])) kids[n].push(v);
          else kids[n] = [kids[n], v];
          continue;
        }
        const e = s.indexOf('<', i); const end = e < 0 ? s.length : e;
        text += ent(s.slice(i, end)); i = end;
      }
      text = text.trim();
      if (!hasKids && !hasAttrs) return text;
      const o = {};
      if (hasAttrs) o.$ = attrs;
      if (text) o._ = text;
      return Object.assign(o, kids);
    }
    misc();
    const root = nameAt(i);
    if (!root) fail('no root element');
    const v = element();
    return { [root]: v };
  };


  function expect(val, msg) {
    const s = { neg: false, deep: false };
    const c = {};
    const check = (ok, m, mn) => { if (s.neg ? ok : !ok) throw AssertionError((msg ? msg + ': ' : '') + (s.neg ? (mn || m.replace(' to ', ' to not ')) : m)); return c; };
    ['to', 'be', 'been', 'is', 'that', 'which', 'and', 'has', 'have', 'with', 'at', 'of', 'same', 'does', 'but', 'also', 'any', 'all', 'itself']
      .forEach(w => Object.defineProperty(c, w, { get() { return c; } }));
    Object.defineProperty(c, 'not', { get() { s.neg = !s.neg; return c; } });
    Object.defineProperty(c, 'deep', { get() { s.deep = true; return c; } });
    const getter = (n, f) => Object.defineProperty(c, n, { get: f });
    c.equal = c.equals = c.eq = x => check(s.deep ? deepEq(val, x) : val === x, `expected ${fmt(val)} to equal ${fmt(x)}`);
    c.eql = x => check(deepEq(val, x), `expected ${fmt(val)} to deeply equal ${fmt(x)}`);
    c.above = c.gt = c.greaterThan = x => check(val > x, `expected ${fmt(val)} to be above ${fmt(x)}`);
    c.below = c.lt = c.lessThan = x => check(val < x, `expected ${fmt(val)} to be below ${fmt(x)}`);
    c.least = c.gte = x => check(val >= x, `expected ${fmt(val)} to be at least ${fmt(x)}`);
    c.most = c.lte = x => check(val <= x, `expected ${fmt(val)} to be at most ${fmt(x)}`);
    c.within = (a, b) => check(val >= a && val <= b, `expected ${fmt(val)} to be within ${a}..${b}`);
    c.a = c.an = t => check(typeOf(val) === String(t).toLowerCase(), `expected ${fmt(val)} to be a ${t}`);
    c.instanceOf = c.instanceof = t => check(val instanceof t, `expected ${fmt(val)} to be an instance of ${t && t.name}`);
    c.include = c.includes = c.contain = c.contains = x => check(
      typeof val === 'string' ? val.indexOf(x) >= 0 : Array.isArray(val) ? val.some(v => s.deep ? deepEq(v, x) : v === x || deepEq(v, x))
        : (val && typeof x === 'object') ? Object.keys(x).every(k => deepEq(val[k], x[k])) : false,
      `expected ${fmt(val)} to include ${fmt(x)}`);
    c.property = function (name, v) {
      const has = val !== null && val !== undefined && (name in Object(val));
      if (arguments.length > 1) check(has && (s.deep ? deepEq(val[name], v) : val[name] === v || deepEq(val[name], v)), `expected ${fmt(val)} to have property '${name}' of ${fmt(v)}`);
      else check(has, `expected ${fmt(val)} to have property '${name}'`);
      return c;
    };
    c.ownProperty = c.haveOwnProperty = n => check(val != null && Object.prototype.hasOwnProperty.call(val, n), `expected ${fmt(val)} to have own property '${n}'`);
    c.length = c.lengthOf = n => check(val != null && val.length === n, `expected ${fmt(val)} to have a length of ${n} but got ${val == null ? 'none' : val.length}`);
    c.oneOf = list => check(list.some(x => deepEq(x, val)), `expected ${fmt(val)} to be one of ${fmt(list)}`);
    c.match = c.matches = re => check(new RegExp(re).test(String(val)), `expected ${fmt(val)} to match ${re}`);
    c.string = x => check(String(val).indexOf(x) >= 0, `expected ${fmt(val)} to contain ${fmt(x)}`);
    c.keys = c.key = (...k) => { const want = Array.isArray(k[0]) ? k[0] : k; return check(val && want.every(x => x in Object(val)), `expected ${fmt(val)} to have keys ${fmt(want)}`); };
    c.members = m => check(Array.isArray(val) && m.length === val.length && m.every(x => val.some(v => deepEq(v, x))), `expected ${fmt(val)} to have the same members as ${fmt(m)}`);
    c.satisfy = f => check(!!f(val), `expected ${fmt(val)} to satisfy the function`);
    c.throw = c.throws = () => { let t = false; try { val(); } catch (e) { t = true; } return check(t, 'expected the function to throw'); };
    getter('ok', () => check(!!val, `expected ${fmt(val)} to be truthy`));
    getter('true', () => check(val === true, `expected ${fmt(val)} to be true`));
    getter('false', () => check(val === false, `expected ${fmt(val)} to be false`));
    getter('null', () => check(val === null, `expected ${fmt(val)} to be null`));
    getter('undefined', () => check(val === undefined, `expected ${fmt(val)} to be undefined`));
    getter('NaN', () => check(Number.isNaN(val), `expected ${fmt(val)} to be NaN`));
    getter('exist', () => check(val !== null && val !== undefined, `expected ${fmt(val)} to exist`));
    getter('empty', () => check(val != null && (typeof val === 'object' && !Array.isArray(val) ? Object.keys(val).length === 0 : val.length === 0), `expected ${fmt(val)} to be empty`));
    return c;
  }

  const scope = name => ({
    get: k => { const v = N.varGet(name, String(k)); return v === null ? undefined : v; },
    set: (k, v) => N.varSet(name, String(k), str(v)),
    unset: k => N.varUnset(name, String(k)),
    has: k => N.varGet(name, String(k)) !== null,
    clear: () => N.varClear(name),
    toObject: () => JSON.parse(N.varAll(name)),
    replaceIn: t => N.replaceIn(String(t), JSON.stringify(st.locals)),
  });

  const headerList = (get, set) => ({
    get: n => { const h = get().find(x => x.name.toLowerCase() === String(n).toLowerCase()); return h ? h.value : undefined; },
    has: n => get().some(x => x.name.toLowerCase() === String(n).toLowerCase()),
    add: h => { const l = get(); l.push({ name: String(h.key), value: str(h.value) }); set(l); },
    upsert: h => { const l = get(); const i = l.findIndex(x => x.name.toLowerCase() === String(h.key).toLowerCase()); if (i >= 0) l[i].value = str(h.value); else l.push({ name: String(h.key), value: str(h.value) }); set(l); },
    remove: n => set(get().filter(x => x.name.toLowerCase() !== (typeof n === 'string' ? n : n.key).toLowerCase())),
    toObject: () => get().reduce((o, h) => (o[h.name] = h.value, o), {}),
    all: () => get().map(h => ({ key: h.name, value: h.value })),
    each: f => get().forEach(h => f({ key: h.name, value: h.value })),
    count: () => get().length,
  });

  const parseQuery = u => { const q = u.indexOf('?'); if (q < 0) return []; return u.slice(q + 1).split('#')[0].split('&').filter(p => p).map(p => { const e = p.indexOf('='); return e < 0 ? { key: p, value: null } : { key: p.slice(0, e), value: p.slice(e + 1) }; }); };
  const withQuery = (u, list) => { const base = u.split('?')[0]; const hash = u.indexOf('#') >= 0 ? u.slice(u.indexOf('#')) : ''; const qs = list.map(p => p.value === null ? p.key : p.key + '=' + p.value).join('&'); return base + (qs ? '?' + qs : '') + hash; };

  function makeRequest() {
    const url = {
      toString: () => st.request.url,
      getHost: () => (st.request.url.split('://')[1] || st.request.url).split(/[/?#]/)[0],
      getPath: () => '/' + ((st.request.url.split('://')[1] || st.request.url).split('?')[0].split('/').slice(1).join('/')),
      getQueryString: () => (st.request.url.split('?')[1] || '').split('#')[0],
      query: {
        get: k => { const p = parseQuery(st.request.url).find(x => x.key === k); return p ? p.value : undefined; },
        has: k => parseQuery(st.request.url).some(x => x.key === k),
        add: p => { const l = parseQuery(st.request.url); l.push({ key: p.key, value: p.value == null ? null : str(p.value) }); st.request.url = withQuery(st.request.url, l); },
        upsert: p => { const l = parseQuery(st.request.url); const i = l.findIndex(x => x.key === p.key); if (i >= 0) l[i].value = str(p.value); else l.push({ key: p.key, value: str(p.value) }); st.request.url = withQuery(st.request.url, l); },
        remove: k => { st.request.url = withQuery(st.request.url, parseQuery(st.request.url).filter(x => x.key !== (typeof k === 'string' ? k : k.key))); },
        toObject: () => parseQuery(st.request.url).reduce((o, p) => (o[p.key] = p.value, o), {}),
        all: () => parseQuery(st.request.url),
      },
    };
    const body = {};
    Object.defineProperty(body, 'raw', { get: () => st.request.body, set: v => { st.request.body = str(v); }, enumerable: true });
    Object.defineProperty(body, 'mode', { get: () => st.request.body === null ? undefined : 'raw', enumerable: true });
    body.update = v => { st.request.body = typeof v === 'object' && v !== null && 'raw' in v ? str(v.raw) : str(v); };
    body.toString = () => st.request.body || '';
    const r = { headers: headerList(() => st.request.headers, l => { st.request.headers = l; }), body };
    Object.defineProperty(r, 'url', { get: () => url, set: v => { st.request.url = String(v); }, enumerable: true });
    Object.defineProperty(r, 'method', { get: () => st.request.method, set: v => { st.request.method = String(v).toUpperCase(); }, enumerable: true });
    r.addHeader = h => r.headers.add(h);
    r.removeHeader = n => r.headers.remove(n);
    r.toJSON = () => ({ url: st.request.url, method: st.request.method, header: r.headers.all(), body: { mode: 'raw', raw: st.request.body } });
    return r;
  }

  function makeResponse(d) {
    if (!d) return undefined;
    const res = {
      code: d.code, status: d.status, responseTime: d.responseTime, responseSize: d.body.length,
      headers: headerList(() => d.headers, () => {}),
      text: () => d.body,
      json: () => { try { return JSON.parse(d.body); } catch (e) { throw new Error('JSONError: ' + e.message); } },
    };
    const to = neg => {
      const ck = (ok, m) => { if (neg ? ok : !ok) throw AssertionError(neg ? m.replace(' to ', ' to not ') : m); };
      const t = {
        have: {
          status: x => ck(typeof x === 'number' ? d.code === x : d.status === x, `expected response to have status code ${x} but got ${d.code}`),
          header: (n, v) => { const h = res.headers.get(n); ck(v === undefined ? h !== undefined : h === v, `expected response to have header ${n}${v === undefined ? '' : ' with value ' + v}`); },
          body: x => ck(x === undefined ? d.body.length > 0 : (x instanceof RegExp ? x.test(d.body) : d.body === x), `expected response body to ${x === undefined ? 'not be empty' : 'equal ' + fmt(x)}`),
          jsonBody: (p, v) => { let j; try { j = JSON.parse(d.body); } catch (e) { ck(false, 'expected response body to be valid JSON'); return; }
            if (p === undefined) return; let cur = j; for (const k of String(p).split('.')) cur = cur == null ? undefined : cur[k];
            ck(v === undefined ? cur !== undefined : deepEq(cur, v), `expected response to have JSON property ${p}${v === undefined ? '' : ' of ' + fmt(v)}`); },
        },
        be: {},
      };
      Object.defineProperty(t.be, 'ok', { get: () => ck(d.code >= 200 && d.code < 300, `expected response code to be 2XX but got ${d.code}`) });
      Object.defineProperty(t.be, 'success', { get: () => ck(d.code >= 200 && d.code < 300, `expected response code to be 2XX but got ${d.code}`) });
      Object.defineProperty(t.be, 'error', { get: () => ck(d.code >= 400, `expected response code to be 4XX or 5XX but got ${d.code}`) });
      Object.defineProperty(t.be, 'clientError', { get: () => ck(d.code >= 400 && d.code < 500, `expected response code to be 4XX but got ${d.code}`) });
      Object.defineProperty(t.be, 'serverError', { get: () => ck(d.code >= 500, `expected response code to be 5XX but got ${d.code}`) });
      Object.defineProperty(t.be, 'notFound', { get: () => ck(d.code === 404, `expected response code to be 404 but got ${d.code}`) });
      Object.defineProperty(t.be, 'json', { get: () => { let ok = true; try { JSON.parse(d.body); } catch (e) { ok = false; } ck(ok, 'expected response body to be valid JSON'); } });
      Object.defineProperty(t, 'not', { get: () => to(!neg) });
      return t;
    };
    Object.defineProperty(res, 'to', { get: () => to(false) });
    return res;
  }

  function record(name, fn) {
    const r = { name: String(name), passed: true, error: null, skipped: false };
    st.tests.push(r);
    const fail = e => { r.passed = false; r.error = e && e.name === 'AssertionError' ? 'AssertionError: ' + e.message.replace(/^AssertionError: /, '') : String(e && e.message !== undefined ? (e.name ? e.name + ': ' : '') + e.message : e); };
    try { const p = fn(); if (p && typeof p.then === 'function') p.then(() => {}, fail); } catch (e) { fail(e); }
  }

  G.__begin = json => {
    const i = JSON.parse(json);
    st = { kind: i.kind, request: { url: i.request.url, method: i.request.method, headers: i.request.headers.map(h => ({ name: h.name, value: h.value })), body: i.request.body === undefined ? null : i.request.body },
      response: i.response, locals: i.locals || {}, tests: [], skip: false, error: null, timers: [], seq: 0, legacy: {}, info: i };
  };

  G.__run = () => {
    const i = st.info;
    const console = {};
    ['log', 'info', 'warn', 'error', 'debug'].forEach(l => console[l] = (...a) => N.log(l, a.map(x => typeof x === 'string' ? x : fmt(x)).join(' ')));
    // The Runner's data row: {{variables}} see it under locals — local > data > environment > collection > globals.
    const data = (() => { try { const d = JSON.parse(i.iterationData || '{}'); return d && typeof d === 'object' && !Array.isArray(d) ? d : {}; } catch (e) { return {}; } })();
    const dataText = {};
    Object.keys(data).forEach(k => { const v = data[k]; dataText[k] = v === null || v === undefined ? '' : (typeof v === 'object' ? JSON.stringify(v) : String(v)); });
    const withData = () => JSON.stringify(Object.assign({}, dataText, st.locals));
    st.withData = withData;
    const variables = {
      get: k => { k = String(k); if (k in st.locals) return st.locals[k]; if (Object.prototype.hasOwnProperty.call(dataText, k)) return dataText[k]; const v = N.lookup(k); return v === null ? undefined : v; },
      set: (k, v) => { st.locals[String(k)] = str(v); },
      has: k => variables.get(k) !== undefined,
      unset: k => { delete st.locals[k]; },
      toObject: () => Object.assign({}, JSON.parse(N.varAll('globals')), JSON.parse(N.varAll('collection')), JSON.parse(N.varAll('environment')), dataText, st.locals),
      replaceIn: t => N.replaceIn(String(t), withData()),
    };
    const iterationData = {
      get(k) { k = String(k); return Object.prototype.hasOwnProperty.call(data, k) ? data[k] : undefined; },
      has(k) { return Object.prototype.hasOwnProperty.call(data, String(k)); },
      toObject() { return JSON.parse(JSON.stringify(data)); },
      toJSON() { return JSON.parse(JSON.stringify(data)); },
      unset(k) { delete data[String(k)]; delete dataText[String(k)]; },
      set() {},
      replaceIn(t) { return N.replaceIn(str(t), withData()); },
    };
    // pm.cookies: the response's Set-Cookie plus the jar's cookies for the request URL
    const cookieList = (() => {
      let list = [];
      try { const j = JSON.parse(N.cookieAll(N.replaceIn(String(st.request.url), withData()))); if (Array.isArray(j)) list = j; } catch (e) {}
      ((i.response && i.response.headers) || []).filter(h => String(h.name).toLowerCase() === 'set-cookie').forEach(h => {
        String(h.value).split(/,(?=\s*[^;,=\s]+=)/).forEach(c => {
          const first = c.split(';')[0]; const at = first.indexOf('=');
          const name = at > 0 ? first.slice(0, at).trim() : '';
          if (name && !list.some(x => x.name === name)) list.push({ name: name, value: first.slice(at + 1).trim() });
        });
      });
      return list;
    })();
    const cookieJar = () => {
      const done = (cb, err, value) => { if (typeof cb === 'function') cb(err ? new Error(err) : null, value); };
      const urlOf = u => (u && typeof u === 'object' && typeof u.toString === 'function') ? u.toString() : String(u);
      return {
        set(url, name, value, cb) {
          let opts = {};
          if (name && typeof name === 'object') { opts = name; cb = value; value = name.value; name = name.name; }
          const err = N.cookieSet(urlOf(url), String(name), value === undefined || value === null ? '' : String(value), JSON.stringify(opts));
          done(cb, err || null, err ? undefined : { name: String(name), value: String(value) });
        },
        get(url, name, cb) {
          const all = JSON.parse(N.cookieAll(urlOf(url)));
          if (all === null) return done(cb, 'Cookie jar is not available here');
          const c = all.find(x => x.name === String(name));
          done(cb, null, c ? c.value : undefined);
        },
        getAll(url, cb) {
          const all = JSON.parse(N.cookieAll(urlOf(url)));
          if (all === null) return done(cb, 'Cookie jar is not available here');
          done(cb, null, all);
        },
        unset(url, name, cb) { const err = N.cookieUnset(urlOf(url), String(name)); done(cb, err || null); },
        clear(url, cb) { const err = N.cookieClear(urlOf(url)); done(cb, err || null); },
      };
    };
    const cookies = {
      one: n => cookieList.find(x => x.name === n), each: fn => cookieList.forEach(fn), filter: fn => cookieList.filter(fn),
      find: fn => cookieList.find(fn), map: fn => cookieList.map(fn), idx: n => cookieList[n],
      get: n => { const c = cookieList.find(x => x.name === n); return c ? c.value : undefined; },
      has: n => cookieList.some(x => x.name === n),
      toObject: () => { const o = {}; cookieList.forEach(c => { o[c.name] = c.value; }); return o; },
      all: () => cookieList.slice(), count: () => cookieList.length,
      jar: cookieJar,
    };
    const environment = Object.assign(scope('environment'), { name: i.environmentName || undefined });
    const response = makeResponse(i.response);
    const test = (n, f) => record(n, f);
    test.skip = n => st.tests.push({ name: String(n), passed: true, error: null, skipped: true });
    const pm = {
      environment, globals: scope('globals'), collectionVariables: scope('collection'), variables,
      request: makeRequest(), response, test, expect,
      info: { eventName: i.kind, iteration: i.iteration, iterationCount: i.iterationCount, requestName: i.requestName || undefined, requestId: i.requestId },
      execution: { skipRequest: () => { st.skip = true; }, setNextRequest: () => {}, location: [] },
      iterationData, cookies,
      visualizer: {
        set(template, data, options) {
          let json = 'null';
          try { json = data === undefined ? 'null' : JSON.stringify(data); }
          catch (e) { throw new Error('pm.visualizer.set: data could not be turned into JSON (' + (e && e.message !== undefined ? e.message : String(e)) + ')'); }
          st.vis = { template: str(template), data: json === undefined ? 'null' : json };
        },
        clear() { st.vis = null; },
      },
      sendRequest: (req, cb) => {
        const spec = typeof req === 'string' ? { url: req, method: 'GET', headers: [] } : {
          url: String(req.url), method: (req.method || 'GET').toUpperCase(),
          headers: Array.isArray(req.header) ? req.header.map(h => ({ name: h.key, value: str(h.value) }))
            : Object.entries(req.header || req.headers || {}).map(([k, v]) => ({ name: k, value: str(v) })),
          body: req.body ? (typeof req.body === 'string' ? req.body : req.body.raw !== undefined ? str(req.body.raw)
            : req.body.urlencoded ? req.body.urlencoded.map(p => encodeURIComponent(p.key) + '=' + encodeURIComponent(str(p.value))).join('&') : str(req.body)) : undefined };
        const out = JSON.parse(N.sendRequest(JSON.stringify(spec), st.withData()));
        const err = out.error ? new Error(out.error) : null;
        const res = err ? undefined : makeResponse(out);
        if (typeof cb === 'function') { cb(err, res); return; }
        return err ? Promise.reject(err) : Promise.resolve(res);
      },
    };
    const tests = st.legacy;
    const postman = {
      setEnvironmentVariable: (k, v) => environment.set(k, v), getEnvironmentVariable: k => environment.get(k), clearEnvironmentVariable: k => environment.unset(k),
      setGlobalVariable: (k, v) => pm.globals.set(k, v), getGlobalVariable: k => pm.globals.get(k), clearGlobalVariable: k => pm.globals.unset(k),
      setNextRequest: () => {},
    };
    const setTimeout = (f, ms) => { const id = ++st.seq; st.timers.push({ id, f, at: (ms | 0) * 1000 + id }); return id; };
    const clearTimeout = id => { st.timers = st.timers.filter(t => t.id !== id); };
    const require = m => {
      if (m === 'crypto-js') return CryptoJS;
      if (m === 'uuid') return { v4: () => N.uuid() };
      if (m === 'chai') return { expect };
      throw new Error(`Module '${m}' is not available in Postix scripts`);
    };
    const r = response;
    const legacyEnv = new Proxy({}, { get: (_, k) => environment.get(k) });
    const legacyGlob = new Proxy({}, { get: (_, k) => pm.globals.get(k) });
    const p = __compiled(pm, console, tests, postman, pm.request, r ? r.text() : undefined, r ? { code: r.code, name: r.status, detail: r.status } : undefined,
      r ? r.responseTime : undefined, r ? r.headers.toObject() : undefined, legacyEnv, legacyGlob, i.iteration, setTimeout, clearTimeout, require);
    if (p && typeof p.then === 'function') p.then(() => {}, e => { st.error = (e && e.name ? e.name + ': ' : '') + (e && e.message !== undefined ? e.message : String(e)); });
  };

  G.__runTimer = () => {
    if (!st.timers.length) return false;
    st.timers.sort((a, b) => a.at - b.at);
    const t = st.timers.shift();
    try { t.f(); } catch (e) { st.error = st.error || ((e.name ? e.name + ': ' : '') + e.message); }
    return true;
  };

  G.__end = () => {
    for (const k of Object.keys(st.legacy)) st.tests.push({ name: k, passed: !!st.legacy[k], error: st.legacy[k] ? null : 'Legacy test failed', skipped: false });
    const out = { request: st.request, locals: st.locals, skip: st.skip, error: st.error, tests: st.tests };
    if (st.vis !== undefined) out.vis = st.vis;
    return JSON.stringify(out);
  };
})(this);
""";
}
