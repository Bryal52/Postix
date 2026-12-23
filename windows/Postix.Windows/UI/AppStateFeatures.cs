using Avalonia.Threading;
using Postix.Core;

namespace Postix.UI;

/// Something a response can be compared with.
public sealed record CompareSource(string Id, string Title, string Detail, HttpResult Response);

/// One collection's mock server as the window sees it.
public sealed class MockSession
{
    public Guid CollectionId { get; init; }
    public int Port { get; set; }
    /// The port Postix picked itself. If another program takes it before Start, the next free one is used;
    /// a port the user typed is never swapped, its error is shown.
    int suggested;
    public MockSession() => Port = suggested = MockServer.FreePort(4010);
    public MockServer? Server { get; private set; }
    public bool Running => Server?.IsRunning == true;
    public string? Error { get; private set; }
    /// Newest first; the last 500.
    public List<MockHit> Hits { get; } = new();
    public string Url => $"http://127.0.0.1:{Port}";
    public event Action? Changed;

    public void Start(RequestCollection c)
    {
        Stop();
        var s = new MockServer(c);
        s.Hit += h => Dispatcher.UIThread.Post(() =>
        {
            Hits.Insert(0, h);
            if (Hits.Count > 500) Hits.RemoveRange(500, Hits.Count - 500);
            Changed?.Invoke();
        });
        try
        {
            for (var attempt = 1; ; attempt++)
            {
                try { s.Start(Port); break; }
                catch (MockServerException) when (Port == suggested && attempt < 10) { Port = suggested = MockServer.FreePort(Port + 1); }
            }
            Server = s; Error = null;
        }
        catch (Exception e) { Error = e.Message; Server = null; }
        Changed?.Invoke();
    }

    public void Update(RequestCollection c) => Server?.Update(c);
    public void Stop() { Server?.Stop(); Server = null; Changed?.Invoke(); }
    public void ClearLog() { Hits.Clear(); Changed?.Invoke(); }
}

public sealed partial class AppState
{
    /// The response a tab showed before its latest one, to compare with.
    public Dictionary<Guid, Execution> PreviousExecutions { get; } = new();

    // MARK: Examples

    public List<ResponseExample> Examples(Guid nodeId) => Workspace.CollectionContaining(nodeId)?.Find(nodeId)?.Examples ?? new();

    /// Why the tab's response can't be saved as an example; null when it can.
    public string? ExampleBlocker(Tab t)
    {
        if (t.Kind != TabKind.Request) return "Only requests have examples";
        if (t.Execution?.Response == null) return "No response yet";
        if (t.NodeId is not Guid id || Workspace.Collections.FirstOrDefault(c => c.Id == t.CollectionId)?.Find(id) == null) return "Save the request first";
        return null;
    }

    /// Saves the tab's response under its request; returns the new example's id.
    public Guid? SaveExample(Tab t, string name)
    {
        if (ExampleBlocker(t) != null || t.Execution?.Response is not { } r) return null;
        var node = Workspace.Collections.First(c => c.Id == t.CollectionId).Find(t.NodeId!.Value)!;
        var n = name.Trim();
        var e = new ResponseExample(n.Length == 0 ? $"{r.Status} {Http.Reason(r.Status)}".Trim() : n, ResponseExample.RequestPart.From(t.Spec), r.Status,
            r.Headers.Select(h => new Header(h.Name, h.Value)).ToList(), r.Body) { DurationMs = r.DurationMs };
        (node.Examples ??= new()).Add(e);
        Log.Info("examples", $"Saved example ({e.Status}, {r.Body.Length} bytes{(e.Truncated ? ", cut at 1 MB" : "")})");
        WorkspaceEdited();
        return e.Id;
    }

    public bool RenameExample(Guid id, string name)
    {
        if (Workspace.Example(id) is not { } x) return false;
        if (name.Trim() is { Length: > 0 } n) x.example.Name = n;
        foreach (var t in Tabs.Where(t => t.Kind == TabKind.Example && t.TargetId == id)) t.Name = x.example.Name;
        WorkspaceEdited();
        TabsChanged?.Invoke();
        return true;
    }

    public void DeleteExample(Guid id)
    {
        if (Workspace.Example(id) is not { } x) return;
        x.request.Examples!.Remove(x.example);
        if (x.request.Examples.Count == 0) x.request.Examples = null;
        foreach (var t in Tabs.Where(t => t.Kind == TabKind.Example && t.TargetId == id).ToList()) Close(t);
        Log.Info("examples", "Deleted an example");
        WorkspaceEdited();
    }

    public void OpenExample(Guid id)
    {
        if (Workspace.Example(id) is { } x) OpenSpecial(TabKind.Example, id, x.example.Name);
    }

    // MARK: Mock servers

    public Dictionary<Guid, MockSession> MockSessions { get; } = new();

    public MockSession MockSession(Guid collectionId)
    {
        if (!MockSessions.TryGetValue(collectionId, out var m)) MockSessions[collectionId] = m = new MockSession { CollectionId = collectionId };
        return m;
    }

    /// Opens the collection's mock server tab and starts the server.
    public void StartMockServer(Guid collectionId)
    {
        if (!Feature.IsOn(Feature.MockServer)) return;
        if (Workspace.Collections.FirstOrDefault(c => c.Id == collectionId) is not { } c) return;
        var m = MockSession(collectionId);
        if (!m.Running) m.Start(c);
        if (!watchingMocks)
        {
            watchingMocks = true;
            // New or changed examples reach running servers at once; a deleted collection stops its server
            WorkspaceChanged += () =>
            {
                foreach (var (id, s) in MockSessions.Where(p => p.Value.Running))
                    if (Workspace.Collections.FirstOrDefault(x => x.Id == id) is { } col) s.Update(col); else s.Stop();
            };
        }
        OpenSpecial(TabKind.Mock, collectionId, "Mock · " + c.Name);
    }

    bool watchingMocks;

    public void StopAllMockServers() { foreach (var m in MockSessions.Values) m.Stop(); }

    // MARK: Compare with…

    /// What the tab's response can be compared with, best first: the response before this one, saved examples of the
    /// request, then history of the same method and URL, then the rest of history.
    public List<CompareSource> CompareSources(Tab t)
    {
        var list = new List<CompareSource>();
        if (t.Execution is not { Response: not null } current) return list;
        string When(DateTime d) => d.ToString("d MMM HH:mm:ss", System.Globalization.CultureInfo.InvariantCulture);
        if (PreviousExecutions.TryGetValue(t.Id, out var prev) && prev.Response is { } pr)
            list.Add(new("prev", "Previous response in this tab", $"{pr.Status} · {When(prev.Date)}", pr));
        if (t.NodeId is Guid nid)
            foreach (var e in Enumerable.Reverse(Examples(nid)))
                list.Add(new("e-" + e.Id, "Example: " + e.Name, e.Status.ToString(), e.AsResult()));
        var same = new List<CompareSource>(); var other = new List<CompareSource>();
        foreach (var h in History)
        {
            if (h.Execution.Response is not { } r || h.Execution.Id == current.Id || ReferenceEquals(h.Execution, current)) continue;
            var src = new CompareSource("h-" + h.Execution.Id, h.Name, $"{h.Spec.Method} {r.Status} · {When(h.Execution.Date)}", r);
            if (h.Spec.Method == t.Spec.Method && h.Spec.Url == t.Spec.Url) same.Add(src); else other.Add(src);
        }
        return list.Concat(same.Take(30)).Concat(other.Take(30)).ToList();
    }

    // MARK: Search

    public void OpenSearchTarget(Search.Target target, MainWindow? w = null)
    {
        switch (target)
        {
            case Search.Target.Request r when Workspace.Collections.FirstOrDefault(c => c.Id == r.CollectionId) is { } c && c.Find(r.NodeId) is { } n:
                if (w != null) { w.SidebarMode = "Collections"; RevealIn(w, c, n.Id); }
                OpenRequest(c, n); break;
            case Search.Target.Collection cc when Workspace.Collections.FirstOrDefault(c => c.Id == cc.Id) is { } c:
                if (w != null) w.SidebarMode = "Collections";
                OpenSpecial(TabKind.Collection, c.Id, c.Name); break;
            case Search.Target.Folder f when Workspace.Collections.FirstOrDefault(c => c.Id == f.CollectionId) is { } c:
                if (w != null) { w.Expanded.Add(c.Id); w.Expanded.Add(f.FolderId); RevealIn(w, c, f.FolderId); w.SidebarMode = "Collections"; }
                OpenSpecial(TabKind.Collection, c.Id, c.Name); break;
            case Search.Target.Environment e when Workspace.Environments.FirstOrDefault(x => x.Id == e.Id) is { } env:
                if (w != null) w.SidebarMode = "Environments";
                OpenSpecial(TabKind.Environment, env.Id, env.Name); break;
            case Search.Target.Globals:
                if (w != null) w.SidebarMode = "Environments";
                OpenSpecial(TabKind.Globals, null, "Globals"); break;
            case Search.Target.History h when History.FirstOrDefault(x => x.Execution.Id == h.ExecutionId) is { } item:
                if (w != null) w.SidebarMode = "History";
                OpenHistory(item); break;
        }
    }

    static void RevealIn(MainWindow w, RequestCollection c, Guid id)
    {
        w.Expanded.Add(c.Id);
        foreach (var f in c.PathTo(id)) w.Expanded.Add(f.Id);
    }
}
