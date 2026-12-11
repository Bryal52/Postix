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
}

/// Runs one request: Pre-request scripts (outermost first), Send, Post-response scripts.
public static class RequestRunner
{
    public static async Task<Execution> Run(RunInput input, VariableStore store, CancellationToken cancel)
    {
        var ex = new Execution();
        var spec = input.Spec.Copy();
        var locals = new Dictionary<string, string>(input.Locals);

        foreach (var s in input.Scripts.Where(s => !string.IsNullOrWhiteSpace(s.Pre)))
        {
            var original = ScriptRequest.From(spec);
            var o = await Task.Run(() => ScriptRunner.Run(true, s.Pre, original, null, locals, store, input.Context, cancel), cancel);
            ex.Logs.AddRange(o.Logs);
            ex.Tests.AddRange(o.Tests);
            locals = o.Locals;
            if (o.Error != null) { ex.Error = "Pre-request script error: " + o.Error; ex.Locals = locals; return ex; }
            o.Request?.ApplyTo(spec, original);
            if (o.Skip) { ex.Skipped = true; ex.Locals = locals; return ex; }
        }

        ResolvedRequest req;
        try { req = Http.Resolve(spec, t => store.ReplaceIn(t, locals)); }
        catch (Exception e) { ex.Error = e.Message; ex.Locals = locals; return ex; }
        ex.Sent = new() { Method = req.Method, Url = req.Url.OriginalString, Headers = req.Headers, Body = req.Body };
        ex.Date = DateTime.Now;
        try { ex.Response = await Http.Send(req, cancel); }
        catch (OperationCanceledException) { ex.Error = "Request cancelled"; ex.Locals = locals; return ex; }
        catch (Exception e) { ex.Error = e.Message; }

        var scriptResponse = ex.Response == null ? null : ScriptResponse.From(ex.Response);
        foreach (var s in input.Scripts.Where(s => !string.IsNullOrWhiteSpace(s.Post)))
        {
            var o = await Task.Run(() => ScriptRunner.Run(false, s.Post, ScriptRequest.From(spec), scriptResponse, locals, store, input.Context, cancel), CancellationToken.None);
            ex.Logs.AddRange(o.Logs);
            ex.Tests.AddRange(o.Tests);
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
    }

    public List<Row> Rows { get; } = new();
    public event Action<Row>? RowDone;

    public async Task Run(Workspace ws, RequestCollection c, IReadOnlyList<Node> requests, int iterations, int delayMs, VariableStore store, CancellationToken cancel)
    {
        for (int it = 0; it < Math.Max(1, iterations); it++)
            foreach (var n in requests)
            {
                if (cancel.IsCancellationRequested) return;
                var input = new RunInput
                {
                    Spec = n.Spec ?? new(),
                    Scripts = RequestRunner.Chain(ws, c, n.Id, n.Scripts),
                    Context = new(n.Name, ws.ActiveEnvironment?.Name, it, iterations),
                };
                var ex = await RequestRunner.Run(input, store, cancel);
                var row = new Row { Name = n.Name, Method = n.Spec?.Method ?? "GET", Iteration = it, Execution = ex };
                Rows.Add(row);
                RowDone?.Invoke(row);
                if (delayMs > 0) { try { await Task.Delay(delayMs, cancel); } catch (OperationCanceledException) { return; } }
            }
    }
}
