namespace Postix.Core;

/// What one Send did: the request as sent, the answer, the scripts' tests and logs.
public sealed class Execution
{
    public sealed class SentRequest
    {
        public string Method { get; set; } = "";
        public string Url { get; set; } = "";
        public List<Header> Headers { get; set; } = new();
        public byte[]? Body { get; set; }
    }

    public Guid Id { get; set; } = Guid.NewGuid();
    public DateTime Date { get; set; } = DateTime.Now;
    public SentRequest? Sent { get; set; }
    public HttpResult? Response { get; set; }
    public string? Error { get; set; }
    public string? ScriptError { get; set; }
    public bool Skipped { get; set; }
    public List<TestResult> Tests { get; set; } = new();
    public List<string> Logs { get; set; } = new();
    public Dictionary<string, string> Locals { get; set; } = new();
    /// Shown instead of an empty body when History no longer keeps it.
    public string? Note { get; set; }
    /// The page made by pm.visualizer.set in a Post-response script (Visualize tab).
    public Visualization? Visualization { get; set; }

    [System.Text.Json.Serialization.JsonIgnore] public int Passed => Tests.Count(t => t.Passed && !t.Skipped);
    [System.Text.Json.Serialization.JsonIgnore] public int Failed => Tests.Count(t => !t.Passed) + (ScriptError == null ? 0 : 1);
}

public sealed class RunInput
{
    public required RequestSpec Spec { get; init; }
    /// Outermost first: environment rows, collection, folders, request.
    public List<Scripts> Scripts { get; init; } = new();
    public Dictionary<string, string> Locals { get; init; } = new();
    public ScriptContext Context { get; init; } = new();
    /// Where OAuth 2.0 tokens are kept; null = the app's store.
    public OAuthTokenStore? OAuthTokens { get; init; }
    /// Cookies sent and kept; null = the app's jar (CookieJar.Shared).
    public CookieJar? Cookies { get; init; }
    /// The Runner's data row for this iteration (text values for {{variables}}; JSON for pm.iterationData in Context).
    public Dictionary<string, string> Data { get; init; } = new();
}

/// Runs one request: Pre-request scripts (outermost first), Send, Post-response scripts.
public static class RequestRunner
{
    public static async Task<Execution> Run(RunInput input, VariableStore store, CancellationToken cancel)
    {
        var ex = new Execution();
        if (input.Spec.IsGrpc)   // gRPC calls run from their own tab, not through the HTTP runner
        {
            ex.Skipped = true;
            ex.Error = "gRPC requests are invoked from their tab";
            return ex;
        }
        // An auth type switched off in Settings → Features: say so rather than send without auth.
        if (Feature.AuthRefusal(input.Spec.Auth.Type) is { } refusal) { ex.Error = refusal; return ex; }
        var spec = input.Spec.Copy();
        var locals = new Dictionary<string, string>(input.Locals);
        // Cookie jar off: a throwaway jar for this request only, nothing kept or written.
        var jar = Feature.IsOn(Feature.CookieJar) ? input.Cookies ?? CookieJar.Shared : new CookieJar();
        var scripts = Feature.IsOn(Feature.Scripts) ? input.Scripts : new List<Scripts>();
        var data = Feature.IsOn(Feature.RunnerData) ? input.Data : new Dictionary<string, string>();

        foreach (var s in scripts.Where(s => !string.IsNullOrWhiteSpace(s.Pre)))
        {
            var original = ScriptRequest.From(spec);
            var o = await Task.Run(() => ScriptRunner.Run(true, s.Pre, original, null, locals, store, input.Context, cancel, jar), cancel);
            ex.Logs.AddRange(o.Logs);
            ex.Tests.AddRange(o.Tests);
            locals = o.Locals;
            if (o.Error != null) { ex.Error = "Pre-request script error: " + o.Error; ex.Locals = locals; return ex; }
            o.Request?.ApplyTo(spec, original);
            if (o.Skip) { ex.Skipped = true; ex.Locals = locals; return ex; }
        }

        ResolvedRequest req;
        // {{variables}}: local > data row > environment > collection > globals (as in Postman)
        Func<string, string> fill = t => store.ReplaceIn(t, data.Count == 0 ? locals : data.Concat(locals).GroupBy(p => p.Key).ToDictionary(g => g.Key, g => g.Last().Value));
        try { req = Http.Resolve(spec, fill); }
        catch (Exception e) { ex.Error = e.Message; ex.Locals = locals; return ex; }
        // Auth that needs the final values: an OAuth 2.0 token, an AWS signature (Digest answers the server's 401 below).
        var auth = spec.Auth;
        bool HasAuthorization() => req.Headers.Any(h => h.Name.Equals("Authorization", StringComparison.OrdinalIgnoreCase));
        try
        {
            if (auth.Type == AuthType.oauth2 && !HasAuthorization())
            {
                var a = OAuth2.Resolved(auth, fill);
                var t = await OAuth2.Token(a, input.OAuthTokens ?? OAuthTokenStore.Shared, req.VerifySsl, cancel);
                var prefix = a.OAuthHeaderPrefix.Trim();
                req.Headers.Add(new("Authorization", prefix.Length == 0 ? t.AccessToken : prefix + " " + t.AccessToken));
            }
            else if (auth.Type == AuthType.awsv4)
                AwsSigV4.Sign(req, fill(auth.AwsAccessKey), fill(auth.AwsSecretKey), fill(auth.AwsRegion).Trim(), fill(auth.AwsService).Trim(), fill(auth.AwsSessionToken));
            else if (auth.Type == AuthType.jwt)
            {
                // Signed now, with the final values: in the Authorization header or a query parameter.
                var token = Jwt.Token(auth, fill);
                if (auth.JwtInHeader)
                {
                    if (!HasAuthorization()) { var px = fill(auth.JwtHeaderPrefix).Trim(); req.Headers.Add(new("Authorization", px.Length == 0 ? token : px + " " + token)); }
                }
                else
                {
                    var u = req.Url.OriginalString;
                    req.Url = new Uri(u + (u.Contains('?') ? "&" : "?") + Uri.EscapeDataString(fill(auth.JwtQueryKey).Trim()) + "=" + Uri.EscapeDataString(token));
                }
            }
        }
        catch (OperationCanceledException) { ex.Error = "Request cancelled"; ex.Locals = locals; return ex; }
        catch (Exception e) { ex.Error = e.Message; ex.Locals = locals; return ex; }
        // Cookies the jar holds for this site, unless the request sets its own Cookie header
        if (!req.Headers.Any(h => h.Name.Equals("Cookie", StringComparison.OrdinalIgnoreCase)) && jar.Header(req.Url) is { } cookie) req.Headers.Add(new("Cookie", cookie));
        ex.Sent = new() { Method = req.Method, Url = req.Url.OriginalString, Headers = req.Headers, Body = req.Body };
        ex.Date = DateTime.Now;
        try
        {
            // NTLM authenticates the connection: its three legs go over one.
            ex.Response = auth.Type == AuthType.ntlm && !HasAuthorization()
                ? await Ntlm.Send(req, fill(auth.Username), fill(auth.Password), fill(auth.NtlmDomain).Trim(), fill(auth.NtlmWorkstation).Trim(), cancel)
                : await Http.Send(req, cancel);
            // Digest: the first answer is a 401 with the challenge; answer it once.
            if (auth.Type == AuthType.digest && ex.Response.Status == 401 && !HasAuthorization() && DigestAuth.Parse(ex.Response.Header("WWW-Authenticate")) is { } c)
            {
                req.Headers.Add(new("Authorization", DigestAuth.Authorization(c, req.Method, DigestAuth.Uri(req.Url), fill(auth.Username), fill(auth.Password))));
                ex.Sent = new() { Method = req.Method, Url = req.Url.OriginalString, Headers = req.Headers, Body = req.Body };
                ex.Response = await Http.Send(req, cancel);
            }
        }
        catch (OperationCanceledException) { ex.Error = "Request cancelled"; ex.Locals = locals; return ex; }
        catch (Exception e) { ex.Error = e.Message; }
        if (ex.Response != null) jar.Store(ex.Response.Headers, req.Url);

        var scriptResponse = ex.Response == null ? null : ScriptResponse.From(ex.Response);
        foreach (var s in scripts.Where(s => !string.IsNullOrWhiteSpace(s.Post)))
        {
            var o = await Task.Run(() => ScriptRunner.Run(false, s.Post, ScriptRequest.From(spec), scriptResponse, locals, store, input.Context, cancel, jar), CancellationToken.None);
            ex.Logs.AddRange(o.Logs);
            ex.Tests.AddRange(o.Tests);
            if (!Feature.IsOn(Feature.Visualizer)) ex.Visualization = null;
            else if (o.Visualization != null) ex.Visualization = o.Visualization; else if (o.VisualizationCleared) ex.Visualization = null;
            locals = o.Locals;
            if (o.Error != null && ex.ScriptError == null) ex.ScriptError = o.Error;
        }
        ex.Locals = locals;
        return ex;
    }

    /// The scripts that run around a saved request, outermost first.
    public static List<Scripts> Chain(Workspace ws, RequestCollection? c, Guid? nodeId, Scripts own)
    {
        var list = new List<Scripts>();
        if (ws.ActiveEnvironment is { } env) list.AddRange(env.ScriptChain());
        if (c != null)
        {
            list.Add(c.Scripts);
            if (nodeId is Guid id) list.AddRange(c.PathTo(id).Select(f => f.Scripts));
        }
        list.Add(own);
        return list.Where(s => !s.IsEmpty).ToList();
    }
}

/// Runs every request of a collection (or folder) in order, a number of times.
public sealed class CollectionRun
{
    public sealed class Row
    {
        public string Name { get; set; } = "";
        public string Method { get; set; } = "";
        public int Iteration { get; set; }
        public Execution Execution { get; set; } = new();
        /// The data row used (first values, short), when the run has a data file.
        public string? Data { get; set; }
    }

    public List<Row> Rows { get; } = new();
    public event Action<Row>? RowDone;

    /// data: one row per iteration (past the end the last row repeats); null runs without data.
    public async Task Run(Workspace ws, RequestCollection c, IReadOnlyList<Node> requests, int iterations, int delayMs, VariableStore store, CancellationToken cancel,
                          RunData? data = null, CookieJar? cookies = null)
    {
        for (int it = 0; it < Math.Max(1, iterations); it++)
        {
            var dataRow = data?.Row(it);
            var dataText = RunData.Text(dataRow);
            var dataSummary = dataRow == null ? null : string.Join(", ", dataText.Take(3).Select(p => p.Key + "=" + (p.Value.Length > 18 ? p.Value[..18] + "…" : p.Value)));
            foreach (var n in requests)
            {
                if (cancel.IsCancellationRequested) return;
                var input = new RunInput
                {
                    Spec = n.Spec ?? new(),
                    Scripts = RequestRunner.Chain(ws, c, n.Id, n.Scripts),
                    Context = new(n.Name, ws.ActiveEnvironment?.Name, it, iterations, data?.RowJson(it)),
                    Data = dataText,
                    Cookies = cookies,
                };
                var ex = await RequestRunner.Run(input, store, cancel);
                var row = new Row { Name = n.Name, Method = n.Spec?.Method ?? "GET", Iteration = it, Execution = ex, Data = dataSummary };
                Rows.Add(row);
                RowDone?.Invoke(row);
                if (delayMs > 0) { try { await Task.Delay(delayMs, cancel); } catch (OperationCanceledException) { return; } }
            }
        }
    }
}
