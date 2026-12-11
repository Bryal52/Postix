using System.Text;
using System.Text.Json.Serialization;
using Avalonia.Threading;
using Postix.Core;

namespace Postix.UI;

public enum TabKind { Request, Environment, Globals, Collection, Runner }

/// One open tab. Request tabs edit a copy of the request; Save writes it back to the collection.
public sealed class Tab
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public TabKind Kind { get; set; } = TabKind.Request;
    public string Name { get; set; } = "";
    public RequestSpec Spec { get; set; } = new();
    public Scripts Scripts { get; set; } = new();
    public Guid? CollectionId { get; set; }
    public Guid? NodeId { get; set; }
    public Guid? TargetId { get; set; }
    /// The request as last saved (JSON), to tell whether the tab has unsaved changes.
    public string? Saved { get; set; }

    [JsonIgnore] public Execution? Execution { get; set; }
    [JsonIgnore] public CancellationTokenSource? Running { get; set; }
    [JsonIgnore] public string Section { get; set; } = "Params";
    [JsonIgnore] public string ResponseSection { get; set; } = "Body";
    [JsonIgnore] public bool Pretty { get; set; } = true;
    [JsonIgnore] public string ScriptSection { get; set; } = "Pre-request";

    public string Snapshot() => Json.Write(new { Name, Spec, Scripts }, false);
    [JsonIgnore] public bool IsBlank => Kind == TabKind.Request && NodeId == null && Spec.Url.Trim().Length == 0 && Scripts.IsEmpty && Spec.Body.Mode == BodyMode.none;
    [JsonIgnore] public bool Dirty => Kind == TabKind.Request && (Saved == null ? !IsBlank : Saved != Snapshot());
    public void MarkSaved() => Saved = Snapshot();

    public string Title => Kind switch
    {
        TabKind.Request => Name.Length > 0 ? Name : Spec.Url.Trim().Length > 0 ? ShortUrl(Spec.Url) : "Untitled Request",
        _ => Name,
    };
    static string ShortUrl(string u)
    {
        var s = System.Text.RegularExpressions.Regex.Replace(u.Split('?')[0], "^[a-zA-Z]+://[^/]*", "");
        return s.Length > 0 ? s : u;
    }
}

sealed class TabsFile
{
    public List<Tab> Tabs { get; set; } = new();
    public Guid? Selected { get; set; }
}

/// Everything the window shows, and every action that changes it. Saving happens shortly after a change.
public sealed class AppState
{
    public Workspace Workspace { get; private set; } = new();
    public List<Tab> Tabs { get; } = new();
    public Tab? Selected { get; private set; }
    public List<HistoryItem> History { get; private set; } = new();
    public AppSettings Settings { get; private set; } = new();
    public List<string> Problems { get; } = new();
    public string DataDir { get; }

    readonly WorkspaceStore? store;
    readonly HistoryStore? historyStore;
    DispatcherTimer? saveTimer;
    bool workspaceDirty, tabsDirty, historyDirty;

    /// The sidebar, the tab strip or the open tab should be redrawn.
    public event Action? WorkspaceChanged, TabsChanged, HistoryChanged;
    public event Action<Tab>? TabUpdated;
    public event Action<string>? Toast;

    public AppState(string? dataDir = null, bool persist = true)
    {
        DataDir = dataDir ?? Paths.Data;
        if (persist)
        {
            store = new WorkspaceStore(DataDir);
            historyStore = new HistoryStore(DataDir);
            Log.Directory = Path.Combine(DataDir, "Logs");
        }
    }

    public void Load()
    {
        if (store != null)
        {
            var (ws, problems) = store.Load();
            Workspace = ws;
            Problems.AddRange(problems);
            History = historyStore!.Load();
            Settings = AppSettings.Load(DataDir);
            try
            {
                var f = Json.Read<TabsFile>(File.ReadAllText(Path.Combine(DataDir, "tabs.json")));
                if (f != null) { Tabs.AddRange(f.Tabs); Selected = Tabs.FirstOrDefault(t => t.Id == f.Selected); }
            }
            catch { }
            Log.Info("app", $"Postix {typeof(AppState).Assembly.GetName().Version?.ToString(3)} started: {ws.Collections.Count} collections, {ws.Environments.Count} environments");
        }
        Tabs.RemoveAll(t => t.Kind != TabKind.Request && !TargetExists(t));
        if (Tabs.Count == 0) Tabs.Add(new Tab());
        Selected ??= Tabs[0];
    }

    public void LoadPreview(Workspace ws, IEnumerable<Tab> tabs)
    {
        Workspace = ws;
        Tabs.Clear(); Tabs.AddRange(tabs);
        if (Tabs.Count == 0) Tabs.Add(new Tab());
        Selected = Tabs[0];
    }

    bool TargetExists(Tab t) => t.Kind switch
    {
        TabKind.Environment => Workspace.Environments.Any(e => e.Id == t.TargetId),
        TabKind.Collection or TabKind.Runner => Workspace.Collections.Any(c => c.Id == t.TargetId),
        _ => true,
    };

    // MARK: Saving

    void Schedule()
    {
        if (saveTimer == null)
        {
            saveTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(600) };
            saveTimer.Tick += (_, _) => { saveTimer!.Stop(); SaveNow(); };
        }
        saveTimer.Stop(); saveTimer.Start();
    }

    public void WorkspaceEdited(bool redraw = true)
    {
        workspaceDirty = true;
        Schedule();
        if (redraw) WorkspaceChanged?.Invoke();
    }

    public void TabsEdited() { tabsDirty = true; Schedule(); }

    public void SaveNow()
    {
        if (store == null) return;
        try
        {
            if (workspaceDirty) { store.Save(Workspace); workspaceDirty = false; }
            if (tabsDirty)
            {
                var f = new TabsFile { Tabs = Tabs.Where(t => !t.IsBlank || Tabs.Count == 1).ToList(), Selected = Selected?.Id };
                AtomicFile.Write(Path.Combine(DataDir, "tabs.json"), Encoding.UTF8.GetBytes(Json.Write(f, false)));
                tabsDirty = false;
            }
            if (historyDirty) { historyStore!.Save(History); historyDirty = false; }
            Settings.Save(DataDir);
        }
        catch (Exception e) { Log.Error("store", "Could not save: " + e.Message); Toast?.Invoke("Could not save: " + e.Message); }
    }

    // MARK: Tabs

    public void Select(Tab t) { Selected = t; TabsEdited(); TabsChanged?.Invoke(); }

    public Tab NewTab(RequestSpec? spec = null, string name = "")
    {
        var t = new Tab { Spec = spec ?? new RequestSpec(), Name = name };
        var at = Selected == null ? Tabs.Count : Tabs.IndexOf(Selected) + 1;
        Tabs.Insert(Math.Clamp(at, 0, Tabs.Count), t);
        Select(t);
        return t;
    }

    public void Close(Tab t)
    {
        t.Running?.Cancel();
        var i = Tabs.IndexOf(t);
        Tabs.Remove(t);
        if (Tabs.Count == 0) Tabs.Add(new Tab());
        if (Selected == t) Selected = Tabs[Math.Clamp(i, 0, Tabs.Count - 1)];
        TabsEdited();
        TabsChanged?.Invoke();
    }

    public void CloseOthers(Tab keep) { foreach (var t in Tabs.Where(t => t != keep).ToList()) Close(t); }

    public void Move(Tab t, int to)
    {
        Tabs.Remove(t);
        Tabs.Insert(Math.Clamp(to, 0, Tabs.Count), t);
        TabsEdited(); TabsChanged?.Invoke();
    }

    public void OpenRequest(RequestCollection c, Node n)
    {
        var open = Tabs.FirstOrDefault(t => t.NodeId == n.Id);
        if (open != null) { Select(open); return; }
        var tab = new Tab { Name = n.Name, Spec = (n.Spec ?? new()).Copy(), Scripts = Json.Clone(n.Scripts), CollectionId = c.Id, NodeId = n.Id };
        tab.MarkSaved();
        // A blank tab in front is reused, as in Postman
        if (Selected is { IsBlank: true } blank && blank.Kind == TabKind.Request) { var i = Tabs.IndexOf(blank); Tabs[i] = tab; }
        else Tabs.Insert(Selected == null ? Tabs.Count : Tabs.IndexOf(Selected) + 1, tab);
        Select(tab);
    }

    public void OpenSpecial(TabKind kind, Guid? target, string name)
    {
        var open = Tabs.FirstOrDefault(t => t.Kind == kind && t.TargetId == target);
        if (open != null) { open.Name = name; Select(open); return; }
        var tab = new Tab { Kind = kind, TargetId = target, Name = name };
        Tabs.Insert(Selected == null ? Tabs.Count : Tabs.IndexOf(Selected) + 1, tab);
        Select(tab);
    }

    public void OpenHistory(HistoryItem h)
    {
        var tab = new Tab { Name = h.Name, Spec = h.Spec.Copy(), Execution = h.Execution };
        Tabs.Insert(Selected == null ? Tabs.Count : Tabs.IndexOf(Selected) + 1, tab);
        Select(tab);
    }

    public void Changed(Tab t) { TabsEdited(); TabUpdated?.Invoke(t); }

    // MARK: Send

    public async Task Send(Tab tab)
    {
        if (tab.Running != null) { tab.Running.Cancel(); return; }
        var ws = Workspace;
        var collection = tab.CollectionId is Guid cid ? ws.Collections.FirstOrDefault(c => c.Id == cid) : null;
        var env = ws.ActiveEnvironment;
        var store = new VariableStore(env?.Dictionary() ?? new(), collection?.VariableValues() ?? new(), RequestEnvironment.Dict(ws.Globals));
        var input = new RunInput
        {
            Spec = tab.Spec,
            Scripts = RequestRunner.Chain(ws, collection, tab.NodeId, tab.Scripts),
            Context = new(tab.Title, env?.Name),
        };
        using var cts = new CancellationTokenSource();
        tab.Running = cts;
        TabUpdated?.Invoke(tab);
        Execution ex;
        try { ex = await RequestRunner.Run(input, store, cts.Token); }
        catch (Exception e) { ex = new Execution { Error = e.Message }; }
        tab.Running = null;
        tab.Execution = ex;

        // What scripts did to variables goes back into the workspace
        if (env != null) RequestEnvironment.Update(env.Values, store.All(VarScope.environment));
        RequestEnvironment.Update(ws.Globals, store.All(VarScope.globals));
        if (collection != null)
        {
            var vars = store.All(VarScope.collection);
            collection.Variables.RemoveAll(v => v.Enabled && v.Key.Length > 0 && !vars.ContainsKey(v.Key));
            foreach (var v in collection.Variables.Where(v => v.Enabled)) if (vars.TryGetValue(v.Key, out var nv)) v.Value = nv;
            foreach (var k in vars.Keys.Where(k => !collection.Variables.Any(v => v.Key == k))) collection.Variables.Add(new KV(k, vars[k]));
        }
        workspaceDirty = true;

        if (ex.Sent != null || ex.Error != null)
        {
            History = HistoryStore.Adding(new HistoryItem { Name = tab.Title, Spec = tab.Spec.Copy(), Execution = ex, CollectionId = tab.CollectionId, NodeId = tab.NodeId }, History);
            historyDirty = true;
            HistoryChanged?.Invoke();
        }
        var target = ex.Sent != null ? $"{ex.Sent.Method} {Redact.Url(ex.Sent.Url)}" : "request";
        if (ex.Response is { } r) Log.Info("send", $"{target} → {r.Status} ({r.DurationMs:0} ms, {r.Body.Length} B), tests {ex.Passed}/{ex.Tests.Count}, console lines: {ex.Logs.Count}");
        else Log.Info("send", $"{target} → {(ex.Skipped ? "skipped" : "error")}");
        Schedule();
        TabUpdated?.Invoke(tab);
        WorkspaceChanged?.Invoke();
    }

    // MARK: Save

    /// Saves a tab that belongs to a collection; false when it needs a name and a place first (Save As).
    public bool Save(Tab tab)
    {
        if (tab.Kind != TabKind.Request) return true;
        var c = Workspace.Collections.FirstOrDefault(x => x.Id == tab.CollectionId);
        var node = c?.Find(tab.NodeId ?? Guid.Empty);
        if (node == null) return false;
        node.Spec = tab.Spec.Copy();
        node.Scripts = Json.Clone(tab.Scripts);
        if (tab.Name.Length > 0) node.Name = tab.Name;
        tab.MarkSaved();
        WorkspaceEdited();
        TabsEdited();
        TabUpdated?.Invoke(tab);
        TabsChanged?.Invoke();
        return true;
    }

    public void SaveAs(Tab tab, string name, RequestCollection c, Node? folder)
    {
        var node = Node.Request(name, tab.Spec.Copy(), Json.Clone(tab.Scripts));
        (folder?.Items ?? c.Items).Add(node);
        tab.Name = name; tab.CollectionId = c.Id; tab.NodeId = node.Id;
        tab.MarkSaved();
        WorkspaceEdited();
        TabsEdited();
        TabsChanged?.Invoke();
        TabUpdated?.Invoke(tab);
    }

    // MARK: Workspace edits

    public RequestCollection NewCollection(string name = "New Collection")
    {
        var c = new RequestCollection { Name = name };
        Workspace.Collections.Add(c);
        WorkspaceEdited();
        return c;
    }

    public Node NewRequest(RequestCollection c, Node? folder)
    {
        var n = Node.Request("New Request", new RequestSpec());
        (folder?.Items ?? c.Items).Add(n);
        WorkspaceEdited();
        OpenRequest(c, n);
        return n;
    }

    public Node NewFolder(RequestCollection c, Node? parent)
    {
        var f = Node.Folder("New Folder");
        (parent?.Items ?? c.Items).Add(f);
        WorkspaceEdited();
        return f;
    }

    public void Rename(Guid id, string name)
    {
        name = name.Trim();
        if (name.Length == 0) return;
        if (Workspace.Collections.FirstOrDefault(c => c.Id == id) is { } c) c.Name = name;
        else if (Workspace.Environments.FirstOrDefault(e => e.Id == id) is { } e) e.Name = name;
        else if (Workspace.CollectionContaining(id)?.Find(id) is { } n)
        {
            n.Name = name;
            foreach (var t in Tabs.Where(t => t.NodeId == id)) { var dirty = t.Dirty; t.Name = name; if (!dirty) t.MarkSaved(); }
        }
        foreach (var t in Tabs.Where(t => t.TargetId == id)) t.Name = t.Kind == TabKind.Runner ? "Run · " + name : name;
        WorkspaceEdited();
        TabsChanged?.Invoke();
    }

    public void Duplicate(Guid id)
    {
        if (Workspace.Collections.FirstOrDefault(c => c.Id == id) is { } c)
        {
            var copy = Json.Clone(c);
            copy.Id = Guid.NewGuid(); copy.Name += " Copy";
            foreach (var n in copy.AllNodes()) n.Id = Guid.NewGuid();
            Workspace.Collections.Insert(Workspace.Collections.IndexOf(c) + 1, copy);
        }
        else if (Workspace.Environments.FirstOrDefault(e => e.Id == id) is { } e)
        {
            var copy = Json.Clone(e);
            copy.Id = Guid.NewGuid(); copy.Name += " Copy";
            foreach (var v in copy.Values) v.Id = Guid.NewGuid();
            Workspace.Environments.Insert(Workspace.Environments.IndexOf(e) + 1, copy);
        }
        else if (Workspace.CollectionContaining(id) is { } col && col.Find(id) is { } n && col.ParentList(id) is { } list)
        {
            var copy = Json.Clone(n);
            copy.Name += " Copy";
            foreach (var x in new[] { copy }.Concat(new RequestCollection { Items = copy.Items }.AllNodes())) x.Id = Guid.NewGuid();
            list.Insert(list.IndexOf(n) + 1, copy);
        }
        WorkspaceEdited();
    }

    /// Collections and environments go to the Trash folder in Postix's data; their tabs close.
    public void Delete(Guid id)
    {
        if (Workspace.Collections.FirstOrDefault(c => c.Id == id) is { } c)
        {
            Workspace.Collections.Remove(c);
            foreach (var t in Tabs.Where(t => t.CollectionId == id || t.TargetId == id).ToList())
                if (t.Kind == TabKind.Request) { t.CollectionId = null; t.NodeId = null; t.Saved = null; } else Close(t);
        }
        else if (Workspace.Environments.FirstOrDefault(e => e.Id == id) is { } e)
        {
            Workspace.Environments.Remove(e);
            if (Workspace.ActiveEnvironmentId == id) Workspace.ActiveEnvironmentId = null;
            foreach (var t in Tabs.Where(t => t.TargetId == id).ToList()) Close(t);
        }
        else if (Workspace.CollectionContaining(id) is { } col)
        {
            var removed = col.Remove(id);
            var gone = removed == null ? new HashSet<Guid>() : new[] { removed }.Concat(new RequestCollection { Items = removed.Items }.AllNodes()).Select(n => n.Id).ToHashSet();
            foreach (var t in Tabs.Where(t => t.NodeId is Guid g && gone.Contains(g))) { t.CollectionId = null; t.NodeId = null; t.Saved = null; }
        }
        WorkspaceEdited();
        TabsChanged?.Invoke();
    }

    public void MoveNode(Guid id, Guid targetCollection, Guid? targetFolder)
    {
        var from = Workspace.CollectionContaining(id);
        var to = Workspace.Collections.FirstOrDefault(c => c.Id == targetCollection);
        if (from == null || to == null || id == targetFolder) return;
        var node = from.Find(id);
        if (node == null) return;
        if (targetFolder is Guid tf && new RequestCollection { Items = node.Items }.Find(tf) != null) return;   // not into itself
        from.Remove(id);
        var list = targetFolder is Guid f && to.Find(f) is { IsFolder: true } folder ? folder.Items : to.Items;
        list.Add(node);
        foreach (var t in Tabs.Where(t => t.NodeId == id)) t.CollectionId = to.Id;
        WorkspaceEdited();
    }

    public RequestEnvironment NewEnvironment(string name = "New Environment")
    {
        var e = new RequestEnvironment { Name = name };
        Workspace.Environments.Add(e);
        WorkspaceEdited();
        OpenSpecial(TabKind.Environment, e.Id, e.Name);
        return e;
    }

    public void SetActiveEnvironment(Guid? id)
    {
        Workspace.ActiveEnvironmentId = id;
        WorkspaceEdited();
    }

    public void ClearHistory()
    {
        History = new();
        historyDirty = true;
        Schedule();
        HistoryChanged?.Invoke();
    }

    // MARK: Import

    public string Import(string text)
    {
        var r = Postman.Import(text);
        if (r.Collection is { } c)
        {
            Workspace.Collections.Add(c);
            WorkspaceEdited();
            Log.Info("import", $"Collection imported: {c.AllNodes().Count(n => !n.IsFolder)} requests");
            return $"Imported collection \"{c.Name}\"" + (r.Note != null ? ". " + r.Note : "");
        }
        if (r.Environment is { } e)
        {
            Workspace.Environments.Add(e);
            WorkspaceEdited();
            Log.Info("import", $"Environment imported: {e.Values.Count} rows");
            return $"Imported environment \"{e.Name}\"" + (r.Note != null ? ". " + r.Note : "");
        }
        if (r.Request is { } s) { NewTab(s); return "Imported a request from curl"; }
        return "Nothing to import";
    }

    /// Variables for {{name}} hints, in the order Send looks them up.
    public VariableInfo VariableInfo(string name, Tab? tab)
    {
        var layers = new List<VariableHint.Layer>();
        if (tab?.Execution?.Locals is { Count: > 0 } locals)
            layers.Add(new("Local", locals.Select(p => new EnvVariable(p.Key, p.Value))));
        if (Workspace.ActiveEnvironment is { } env) layers.Add(new("Environment · " + env.Name, env.Values));
        if (tab?.CollectionId is Guid cid && Workspace.Collections.FirstOrDefault(c => c.Id == cid) is { } col)
            layers.Add(new("Collection · " + col.Name, col.Variables.Select(v => new EnvVariable(v.Key, v.Value, enabled: v.Enabled))));
        layers.Add(new("Globals", Workspace.Globals));
        return VariableHint.Info(name, layers);
    }

    public void Notify(string message) => Toast?.Invoke(message);
}
