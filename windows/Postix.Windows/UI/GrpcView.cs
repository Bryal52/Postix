using System.Security.Cryptography.X509Certificates;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using Postix.Core;
using Postix.Core.Grpc;

namespace Postix.UI;

public sealed partial class AppState
{
    /// A new, unsaved gRPC request in its own tab (also Ctrl+Shift+G and "+" → gRPC Request).
    public Tab NewGrpcTab() => NewTab(GrpcRequestSpec(), "New gRPC Request");

    /// Adds a gRPC request to a collection or folder and opens it.
    public Node NewGrpcRequest(RequestCollection c, Node? folder)
    {
        var n = Node.Request("New gRPC Request", GrpcRequestSpec());
        (folder?.Items ?? c.Items).Add(n);
        WorkspaceEdited();
        OpenRequest(c, n);
        return n;
    }

    public static RequestSpec GrpcRequestSpec() => new() { Method = "GRPC", Grpc = new GrpcSpec() };

    public GrpcSession GrpcSessionFor(Tab t) => GrpcSession.For(t.Id);
}

/// One per gRPC tab: the loaded types and the current / last call. Changes are raised on the UI thread.
public sealed class GrpcSession
{
    static readonly Dictionary<Guid, GrpcSession> All = new();
    public static GrpcSession For(Guid tabId)
    {
        lock (All) { if (!All.TryGetValue(tabId, out var s)) All[tabId] = s = new GrpcSession(); return s; }
    }

    public ProtoSchema? Schema;
    public string SchemaKey = "";
    public string SchemaStatus = "";
    public string? SchemaError;
    public bool Loading;
    public GrpcExchange? Exchange;
    public bool Running;
    /// Bidirectional stream open, waiting for more messages.
    public bool StreamOpen;
    public event Action? Changed;
    GrpcCall? call;
    ProtoMethod? method;
    DateTime started;
    /// Tests swap in a fixed lookup; the app uses Certificates & Proxy.
    public Func<string, int, X509Certificate2?> Identity = (host, port) => NetworkConfig.Shared?.Identity(host, port);

    void Notify() { if (Dispatcher.UIThread.CheckAccess()) Changed?.Invoke(); else Dispatcher.UIThread.Post(() => Changed?.Invoke()); }

    public static string Key(GrpcSpec g, string url) => g.Source == GrpcSource.reflection
        ? $"r|{url}|{g.Insecure}" : $"f|{g.Source}|{g.ProtoPath}|{string.Join(":", g.ImportPaths)}";

    static GrpcTarget Target(string url, bool insecure)
    {
        var t = Grpc.Target(url, insecure);
        if (NetworkMode.BlockReason(t.Host) is { } why) { NetworkMode.Blocked(); throw new GrpcException(why); }
        return t;
    }

    X509Certificate2? IdentityFor(GrpcTarget t)
    {
        if (!t.Tls) return null;
        try { return Identity(t.Host, t.Port); }
        catch (CertificateException e) { throw new GrpcException(e.Message); }
    }

    /// Loads the types: from the server (reflection) or from the chosen file.
    public async Task LoadSchema(GrpcSpec g, string url, List<(string, string)> metadata)
    {
        Loading = true; SchemaError = null; Notify();
        try
        {
            ProtoSchema schema;
            if (g.Source == GrpcSource.reflection)
            {
                var t = Target(url, g.Insecure);
                schema = await GrpcReflection.Schema(t, metadata, IdentityFor(t));
            }
            else schema = await Task.Run(g.LoadSchema);
            Schema = schema;
            SchemaKey = Key(g, url);
            var n = schema.Methods.Count();
            SchemaStatus = $"{n} method{(n == 1 ? "" : "s")} in {schema.Services.Count} service{(schema.Services.Count == 1 ? "" : "s")}"
                + (g.Source == GrpcSource.reflection ? " · from server reflection" : " · from " + Path.GetFileName(g.ProtoPath))
                + (schema.Warnings.Count == 0 ? "" : " · " + string.Join("; ", schema.Warnings));
            Log.Info("grpc", $"Loaded {n} methods ({g.Source})");
        }
        catch (Exception e)
        {
            SchemaError = e.Message; SchemaStatus = "";
            Log.Info("grpc", $"Could not load the types ({g.Source})");
        }
        finally { Loading = false; Notify(); }
    }

    /// Starts the call and sends the editor's message(s). Unary and server streaming close our side at once;
    /// client streaming sends every message (split by "---") and closes; bidirectional stays open for more.
    public async Task Invoke(GrpcSpec g, string url, List<(string, string)> metadata, string messageText)
    {
        if (Running) return;
        Exchange = new GrpcExchange { Method = g.Method };
        Running = true; started = DateTime.Now; Notify();
        try
        {
            var t = Target(url, g.Insecure);
            if (Schema == null || SchemaKey != Key(g, url))
            {
                await LoadSchema(g, url, metadata);
                if (SchemaError is { } e) throw new GrpcException(e);
            }
            var schema = Schema ?? throw new GrpcException("No types loaded");
            if (g.Method.Length == 0) throw new GrpcException("Choose a method");
            var m = schema.Method(g.Method) ?? throw new GrpcException($"{g.Method} is not in the loaded types — reload them or choose another method");
            method = m;
            var codec = new ProtoJson(schema);
            var texts = m.ClientStreaming ? GrpcSpec.Messages(messageText) : new List<string> { messageText };
            var encoded = texts.Select(x => codec.Encode(x, m.Input)).ToList();
            var c = new GrpcCall(t, m.Path, metadata, g.Timeout > 0 ? g.Timeout : null, IdentityFor(t));
            c.OnUpdate = u => Dispatcher.UIThread.Post(() => Update(u, codec, m.Output));
            call = c;
            c.Start();
            for (var i = 0; i < encoded.Count; i++)
            {
                c.Send(encoded[i], !m.ClientStreaming && i == encoded.Count - 1);
                Exchange.Items.Add(new GrpcExchange.Item(true, texts[i].Trim(), encoded[i].Length));
            }
            if (m.ClientStreaming) { if (m.ServerStreaming) StreamOpen = true; else c.CloseSend(); }
            Log.Info("grpc", $"Invoked {m.Path} ({m.Kind})");
            Notify();
        }
        catch (Exception e)
        {
            Exchange!.Error = e.Message;
            Exchange.DurationMs = (DateTime.Now - started).TotalMilliseconds;
            Running = false;
            Notify();
        }
    }

    /// Bidirectional: one more message on the open stream.
    public void SendMore(string text)
    {
        if (call == null || method == null || Schema == null || !StreamOpen) return;
        try
        {
            var d = new ProtoJson(Schema).Encode(text, method.Input);
            call.Send(d, false);
            Exchange?.Items.Add(new GrpcExchange.Item(true, text.Trim(), d.Length));
        }
        catch (Exception e) { if (Exchange != null) Exchange.Error = e.Message; }
        Notify();
    }

    public void EndStream()
    {
        if (call == null || !StreamOpen) return;
        StreamOpen = false;
        call.CloseSend();
        Notify();
    }

    public void Cancel() { call?.Cancel(); StreamOpen = false; Notify(); }

    void Update(GrpcCall.Update u, ProtoJson codec, string output)
    {
        if (Exchange == null) return;
        switch (u)
        {
            case GrpcCall.Headers h: Exchange.Headers = h.List; break;
            case GrpcCall.Message m:
                string json;
                try { json = codec.Decode(m.Data, output); } catch { json = $"<could not read {m.Data.Length} bytes as {output}>"; }
                Exchange.Items.Add(new GrpcExchange.Item(false, json, m.Data.Length));
                break;
            case GrpcCall.Finished f:
                if (f.BeforeHeaders && f.Code != 1) Exchange.Error = f.Text;
                else { Exchange.StatusCode = f.Code; Exchange.StatusMessage = f.Text; Exchange.Trailers = f.Trailers; }
                Exchange.DurationMs = (DateTime.Now - started).TotalMilliseconds;
                Running = false; StreamOpen = false;
                call?.Dispose(); call = null;
                Log.Info("grpc", $"{output.Split('.').Last()} call finished: {f.Name}");
                break;
        }
        Notify();
    }
}

/// A gRPC request tab: address · method · Invoke, panes (Message, Metadata, Types, Settings) and the call's messages.
public sealed class GrpcView : Grid
{
    readonly AppState s;
    readonly Tab t;
    readonly MainWindow w;
    readonly GrpcSession session;
    readonly TextBox name = new() { Watermark = "Untitled gRPC Request", FontSize = 14, FontWeight = FontWeight.SemiBold };
    readonly TextBox address = new() { Watermark = "Server address, like localhost:50051 or grpcs://api.example.com", Name = "grpcAddress" };
    readonly Button lockButton = new() { Name = "grpcTls" };
    readonly ContentControl invokeSlot = new();
    readonly ContentControl methodRow = new();
    readonly ContentControl paneTabs = new();
    readonly ContentControl pane = new();
    readonly ContentControl response = new();
    readonly TextBox message = new() { Name = "grpcMessage" };
    string section = "Message";
    string responseSection = "Messages";

    GrpcSpec G => t.Spec.Grpc ??= new GrpcSpec();
    public GrpcSession Session => session;

    public GrpcView(AppState state, Tab tab, MainWindow window)
    {
        s = state; t = tab; w = window;
        session = state.GrpcSessionFor(tab);
        RowDefinitions = new RowDefinitions("Auto,Auto,Auto,Auto,*,1,*");

        // Name, Save
        var crumb = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), Margin = new Thickness(16, 12, 16, 0) };
        var col = t.CollectionId is Guid cid ? s.Workspace.Collections.FirstOrDefault(c => c.Id == cid)?.Name : null;
        crumb.Children.Add(new TextBlock { Text = col != null ? col + "  /  " : "", VerticalAlignment = VerticalAlignment.Center, FontSize = 13 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        name.Classes.Add("url");
        name.Text = t.Name;
        name.TextChanged += (_, _) => { t.Name = name.Text ?? ""; s.Changed(t); };
        Grid.SetColumn(name, 1); crumb.Children.Add(name);
        var save = Kit.Button("Save", Icons.Save, null, "Save (Ctrl+S)", () => _ = w.SaveSelected());
        Grid.SetColumn(save, 2); crumb.Children.Add(save);
        Children.Add(crumb);

        // gRPC · lock · address · Invoke
        var bar = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,1,Auto,*,Auto") };
        var badge = Kit.Pill("gRPC", Kit.Brush("Teal"), 12);
        badge.Margin = new Thickness(8, 0);
        bar.Children.Add(badge);
        var sep = new Border { Width = 1, Margin = new Thickness(0, 6) }.Res(Border.BackgroundProperty, "Border");
        Grid.SetColumn(sep, 1); bar.Children.Add(sep);
        lockButton.Classes.Add("ghost");
        lockButton.Margin = new Thickness(4, 0, 0, 0);
        lockButton.Click += (_, _) => ToggleTls();
        Grid.SetColumn(lockButton, 2); bar.Children.Add(lockButton);
        address.Classes.Add("url");
        address.Text = G.Url;
        address.TextChanged += (_, _) => { G.Url = address.Text ?? ""; RenderLock(); s.Changed(t); };
        address.KeyDown += (_, e) => { if (e.Key == Avalonia.Input.Key.Enter) Invoke(); };
        Grid.SetColumn(address, 3); bar.Children.Add(address);
        invokeSlot.Margin = new Thickness(6, 4, 4, 4);
        Grid.SetColumn(invokeSlot, 4); bar.Children.Add(invokeSlot);
        var box = new Border { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Child = bar, Margin = new Thickness(16, 10, 16, 6) };
        box.Res(Border.BackgroundProperty, "Surface").Res(Border.BorderBrushProperty, "Border");
        Grid.SetRow(box, 1); Children.Add(box);

        methodRow.Margin = new Thickness(16, 2, 16, 4);
        Grid.SetRow(methodRow, 2); Children.Add(methodRow);
        paneTabs.Margin = new Thickness(12, 2, 16, 4);
        Grid.SetRow(paneTabs, 3); Children.Add(paneTabs);
        pane.Margin = new Thickness(16, 0, 16, 10);
        Grid.SetRow(pane, 4); Children.Add(pane);
        var line = Kit.HLine(); Grid.SetRow(line, 5); Children.Add(line);
        Grid.SetRow(response, 6); Children.Add(response);

        message.Classes.Add("code");
        message.Text = G.Message;
        message.TextChanged += (_, _) => { G.Message = message.Text ?? ""; s.Changed(t); };

        session.Changed += Refresh;
        DetachedFromVisualTree += (_, _) => session.Changed -= Refresh;
        RenderLock(); Refresh();
    }

    void Refresh()
    {
        invokeSlot.Content = session.Running
            ? Kit.Button("Cancel", null, null, "Cancel the call", () => session.Cancel())
            : PrimaryInvoke();
        RenderMethod(); RenderPaneTabs(); RenderPane(); RenderResponse();
    }

    Button PrimaryInvoke()
    {
        var b = Kit.Button("Invoke", Icons.Send, "primary", "Invoke (Ctrl+Enter)", Invoke);
        b.Name = "grpcInvoke";
        b.MinWidth = 86;
        return b;
    }

    bool IsTls => G.Url.TrimStart().StartsWith("grpcs://", StringComparison.OrdinalIgnoreCase) || G.Url.TrimStart().StartsWith("https://", StringComparison.OrdinalIgnoreCase);

    void RenderLock()
    {
        var icon = Kit.Icon(Icons.Lock, 14);
        icon.Foreground = Kit.Brush(IsTls ? "Green" : "TextTertiary");
        lockButton.Content = icon;
        ToolTip.SetTip(lockButton, IsTls ? "TLS on (grpcs://). Click for plaintext." : "Plaintext (h2c). Click for TLS.");
    }

    void ToggleTls()
    {
        var u = G.Url.Trim();
        foreach (var p in new[] { "grpcs://", "https://", "grpc://", "http://" })
            if (u.StartsWith(p, StringComparison.OrdinalIgnoreCase)) u = u[p.Length..];
        address.Text = (IsTls ? "" : "grpcs://") + u;
    }

    ProtoMethod? CurrentMethod => session.Schema?.Method(G.Method);

    void RenderMethod()
    {
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,Auto,*,Auto,Auto") };
        var label = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        label.Children.Add(Kit.Text("ƒ", 13, FontWeight.SemiBold, "secondary"));
        var txt = Kit.Text(G.Method.Length == 0 ? "Choose a method" : G.Method, 12.5, FontWeight.Medium, G.Method.Length == 0 ? "tertiary" : null);
        txt.FontFamily = (FontFamily)Application.Current!.FindResource("Mono")!;
        txt.MaxWidth = 520;
        label.Children.Add(txt);
        label.Children.Add(Kit.Text("▾", 11, FontWeight.Normal, "secondary"));
        var pick = new Button { Content = label, Name = "grpcMethod" };
        pick.Classes.Add("ghost");
        var menu = new MenuFlyout();
        if (session.Schema is { } schema && schema.Services.Count > 0)
        {
            foreach (var svc in schema.Services)
            {
                menu.Items.Add(new MenuItem { Header = svc.FullName, IsEnabled = false });
                foreach (var m in svc.Methods)
                {
                    var mi = new MenuItem { Header = $"    {m.Name}  ·  {m.Kind}" };
                    mi.Click += (_, _) => Pick(m);
                    menu.Items.Add(mi);
                }
            }
        }
        else menu.Items.Add(new MenuItem { Header = session.Loading ? "Loading…" : "Load the types first", IsEnabled = false });
        pick.Flyout = menu;
        row.Children.Add(pick);
        if (CurrentMethod is { } cm)
        {
            var kind = Kit.Pill(cm.Kind, Kit.Brush(cm.ClientStreaming || cm.ServerStreaming ? "Purple" : "TextSecondary"));
            kind.Margin = new Thickness(8, 0, 0, 0);
            Grid.SetColumn(kind, 1); row.Children.Add(kind);
        }
        if (session.Loading)
        {
            var busy = Kit.Text("Loading…", 12, FontWeight.Normal, "secondary");
            busy.Margin = new Thickness(0, 0, 8, 0);
            Grid.SetColumn(busy, 3); row.Children.Add(busy);
        }
        var load = Kit.Button(session.Schema == null ? "Load Types" : "Reload Types", null, null, "Ask the server (reflection) or read the chosen file", () => _ = session.LoadSchema(G, Resolve(G.Url), Metadata()));
        load.Name = "grpcLoadTypes";
        load.IsEnabled = !session.Loading;
        Grid.SetColumn(load, 4); row.Children.Add(load);
        methodRow.Content = row;
    }

    void Pick(ProtoMethod m)
    {
        var had = G.Method;
        G.Method = m.Path;
        var msg = (message.Text ?? "").Trim();
        if (had != m.Path && (msg.Length == 0 || msg == "{}") && session.Schema != null)
            message.Text = new ProtoJson(session.Schema).Example(m.Input);
        s.Changed(t);
        Refresh();
    }

    void RenderPaneTabs()
    {
        var meta = G.Metadata.Count(k => k.Enabled && k.Key.Trim().Length > 0);
        paneTabs.Content = Kit.Sections(new (string, string?)[]
        {
            ("Message", null), ("Metadata", meta > 0 ? meta.ToString() : null), ("Types", session.SchemaError != null ? "•" : null), ("Settings", null),
        }, section, p => { section = p; RenderPaneTabs(); RenderPane(); });
    }

    void RenderPane()
    {
        switch (section)
        {
            case "Metadata":
                pane.Content = new KvTable(G.Metadata, () => { s.Changed(t); RenderPaneTabs(); }, keyHint: "Key", valueHint: "Value");
                break;
            case "Types": pane.Content = TypesPane(); break;
            case "Settings": pane.Content = SettingsPane(); break;
            default:
            {
                var g = new Grid { RowDefinitions = new RowDefinitions("*,Auto") };
                if (message.Parent is Panel old) old.Children.Remove(message);
                g.Children.Add(message);
                var bottom = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 6, 0, 0) };
                if (CurrentMethod is { ClientStreaming: true } cm)
                    bottom.Children.Add(Kit.Text(cm.ServerStreaming ? "Bidirectional: Invoke opens the stream and sends these; then send more." : "Client streaming: separate messages with a line of ---", 11, FontWeight.Normal, "tertiary"));
                if (session.StreamOpen)
                {
                    bottom.Children.Add(Kit.Button("Send Message", null, null, "Send the editor's message on the open stream", () => session.SendMore(Resolve(message.Text ?? ""))));
                    bottom.Children.Add(Kit.Button("End Stream", null, null, "Close our side of the stream", () => session.EndStream()));
                }
                if (CurrentMethod is { } m && session.Schema is { } sc)
                {
                    var ex = Kit.Button("Example Message", null, null, $"Fill in every field of {m.Input} with a sample value", () => message.Text = new ProtoJson(sc).Example(m.Input));
                    ex.Name = "grpcExample";
                    bottom.Children.Add(ex);
                }
                Grid.SetRow(bottom, 1); g.Children.Add(bottom);
                pane.Content = g;
                break;
            }
        }
    }

    Control TypesPane()
    {
        var p = new StackPanel { Spacing = 10 };
        var seg = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        foreach (var (src, label) in new[] { (GrpcSource.reflection, "Server reflection"), (GrpcSource.protoFile, ".proto file"), (GrpcSource.descriptorSet, "Descriptor set") })
        {
            var b = new Button { Content = label };
            b.Classes.Add("section");
            if (G.Source == src) b.Classes.Add("selected");
            b.Click += (_, _) => { G.Source = src; s.Changed(t); RenderPane(); };
            seg.Children.Add(b);
        }
        p.Children.Add(seg);
        if (G.Source != GrpcSource.reflection)
        {
            var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
            var path = Kit.Text(G.ProtoPath.Length == 0 ? "No file chosen" : G.ProtoPath, 12, FontWeight.Normal, G.ProtoPath.Length == 0 ? "tertiary" : null);
            path.FontFamily = (FontFamily)Application.Current!.FindResource("Mono")!;
            row.Children.Add(path);
            var choose = Kit.Button("Choose…", null, null, null, () => _ = Choose());
            Grid.SetColumn(choose, 1); row.Children.Add(choose);
            p.Children.Add(row);
            if (G.Source == GrpcSource.protoFile)
            {
                var imp = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto") };
                imp.Children.Add(Kit.Text("Import folders: " + (G.ImportPaths.Count == 0 ? "the file's folder" : string.Join(", ", G.ImportPaths)), 11.5, FontWeight.Normal, "secondary"));
                var add = Kit.Button("Add Folder…", null, null, null, () => _ = AddFolder());
                Grid.SetColumn(add, 1); imp.Children.Add(add);
                if (G.ImportPaths.Count > 0)
                {
                    var clear = Kit.Button("Clear", null, null, null, () => { G.ImportPaths.Clear(); s.Changed(t); RenderPane(); });
                    clear.Margin = new Thickness(6, 0, 0, 0);
                    Grid.SetColumn(clear, 2); imp.Children.Add(clear);
                }
                p.Children.Add(imp);
            }
        }
        else p.Children.Add(Kit.Text("Postix asks the server which services it has (grpc.reflection v1 / v1alpha).", 11.5, FontWeight.Normal, "tertiary"));
        if (session.SchemaError is { } e)
            p.Children.Add(new SelectableTextBlock { Text = "⚠ " + e, FontSize = 12, TextWrapping = TextWrapping.Wrap }.Res(SelectableTextBlock.ForegroundProperty, "Red"));
        else if (session.SchemaStatus.Length > 0)
            p.Children.Add(new TextBlock { Text = "✓ " + session.SchemaStatus, FontSize = 12, TextWrapping = TextWrapping.Wrap }.Res(TextBlock.ForegroundProperty, "Green"));
        return p;
    }

    Control SettingsPane()
    {
        var p = new StackPanel { Spacing = 12 };
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        row.Children.Add(new TextBlock { Text = "Deadline", Width = 130, VerticalAlignment = VerticalAlignment.Center });
        var dl = new TextBox { Text = G.Timeout.ToString(System.Globalization.CultureInfo.InvariantCulture), Width = 80 };
        dl.TextChanged += (_, _) => { if (double.TryParse(dl.Text, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var v) && v >= 0) { G.Timeout = v; s.Changed(t); } };
        row.Children.Add(dl);
        row.Children.Add(Kit.Text("seconds (0 = none)", 12.5, FontWeight.Normal, "tertiary"));
        p.Children.Add(row);
        var cb = new CheckBox { Content = "Allow a self-signed server certificate (TLS)", IsChecked = G.Insecure };
        cb.IsCheckedChanged += (_, _) => { G.Insecure = cb.IsChecked == true; s.Changed(t); };
        p.Children.Add(cb);
        p.Children.Add(new TextBlock { Text = "Client certificates (mTLS) come from Settings → Certificates & Proxy. Proxies are not used for gRPC.", FontSize = 11.5, TextWrapping = TextWrapping.Wrap }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
        return p;
    }

    async Task Choose()
    {
        var top = TopLevel.GetTopLevel(this);
        if (top == null) return;
        var types = G.Source == GrpcSource.protoFile
            ? new[] { new FilePickerFileType(".proto") { Patterns = new[] { "*.proto" } } }
            : new[] { new FilePickerFileType("Descriptor set") { Patterns = new[] { "*.pb", "*.protoset", "*.desc", "*" } } };
        var files = await top.StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions { AllowMultiple = false, FileTypeFilter = types });
        if (files.Count == 0 || files[0].TryGetLocalPath() is not { } path) return;
        G.ProtoPath = path;
        s.Changed(t);
        await session.LoadSchema(G, Resolve(G.Url), Metadata());
    }

    async Task AddFolder()
    {
        var top = TopLevel.GetTopLevel(this);
        if (top == null) return;
        var dirs = await top.StorageProvider.OpenFolderPickerAsync(new FolderPickerOpenOptions { AllowMultiple = false });
        if (dirs.Count == 0 || dirs[0].TryGetLocalPath() is not { } path) return;
        G.ImportPaths.Add(path);
        s.Changed(t);
        RenderPane();
    }

    // MARK: Response

    void RenderResponse()
    {
        if (session.Exchange is { } blocked && NetworkMode.IsOfflineBlock(blocked.Error))
        {
            response.Content = OfflinePanel.Build(blocked.Error!, () => { NetworkModeController.Shared.SetOnline(true); Invoke(); });
            return;
        }
        if (session.Exchange is not { } ex)
        {
            var empty = new StackPanel { Spacing = 8, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            empty.Children.Add(Kit.Text("Choose a method and press Invoke", 13, FontWeight.Normal, "secondary"));
            response.Content = empty;
            return;
        }
        var g = new Grid { RowDefinitions = new RowDefinitions("Auto,Auto,*") };
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto,Auto"), Margin = new Thickness(12, 8, 16, 4) };
        string? Count(int n) => n > 0 ? n.ToString() : null;
        head.Children.Add(Kit.Sections(new (string, string?)[] { ("Messages", Count(ex.Items.Count)), ("Metadata", Count(ex.Headers.Count)), ("Trailers", Count(ex.Trailers.Count)) },
            responseSection, p => { responseSection = p; RenderResponse(); }));
        if (session.Running)
        {
            var busy = Kit.Text(session.StreamOpen ? "Stream open" : "Waiting…", 11.5, FontWeight.Normal, "secondary");
            busy.Margin = new Thickness(0, 0, 8, 0);
            Grid.SetColumn(busy, 1); head.Children.Add(busy);
        }
        if (ex.StatusCode is { } code)
        {
            var pill = Kit.Pill(code == 0 ? "OK" : $"{code} {Grpc.StatusName(code)}", Kit.Brush(code == 0 ? "Green" : "Red"));
            pill.Name = "grpcStatus";
            Grid.SetColumn(pill, 2); head.Children.Add(pill);
        }
        else if (ex.Error != null) { var pill = Kit.Pill("Error", Kit.Brush("Red")); Grid.SetColumn(pill, 2); head.Children.Add(pill); }
        if (ex.DurationMs is { } ms)
        {
            var d = new TextBlock { Text = Kit.DurationText(ms), FontSize = 11.5, FontWeight = FontWeight.SemiBold, Foreground = Kit.DurationBrush(ms), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) };
            Grid.SetColumn(d, 3); head.Children.Add(d);
        }
        g.Children.Add(head);
        var err = ex.Error ?? (ex.StatusCode is { } c2 && c2 != 0 && ex.StatusMessage.Length > 0 ? ex.StatusMessage : null);
        if (err != null)
        {
            var e = new SelectableTextBlock { Text = err, FontSize = 12.5, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(16, 2, 16, 6) }.Res(SelectableTextBlock.ForegroundProperty, "Red");
            Grid.SetRow(e, 1); g.Children.Add(e);
        }
        Control body = responseSection switch
        {
            "Metadata" => HeaderList(ex.Headers, "No metadata in the response headers"),
            "Trailers" => HeaderList(ex.Trailers, "No trailers"),
            _ => Messages(ex),
        };
        Grid.SetRow(body, 2); g.Children.Add(body);
        response.Content = g;
    }

    Control Messages(GrpcExchange ex)
    {
        var list = new StackPanel { Spacing = 8, Margin = new Thickness(16, 6, 16, 14) };
        foreach (var item in ex.Items)
        {
            var card = new StackPanel { Spacing = 4 };
            var top = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,Auto,Auto,Auto,*,Auto") };
            top.Children.Add(new TextBlock { Text = item.Outgoing ? "↑" : "↓", FontWeight = FontWeight.Bold, Foreground = Kit.Brush(item.Outgoing ? "Accent" : "Green"), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 6, 0) });
            var dir = Kit.Text(item.Outgoing ? "Sent" : "Received", 11.5, FontWeight.SemiBold); Grid.SetColumn(dir, 1); top.Children.Add(dir);
            var time = Kit.Text(item.Date.ToString("HH:mm:ss", System.Globalization.CultureInfo.InvariantCulture), 11, FontWeight.Normal, "tertiary"); time.Margin = new Thickness(8, 0, 0, 0); Grid.SetColumn(time, 2); top.Children.Add(time);
            var size = Kit.Text(item.Bytes < 1024 ? $"{item.Bytes} B" : $"{item.Bytes / 1024.0:0.#} KB", 11, FontWeight.Normal, "tertiary"); size.Margin = new Thickness(8, 0, 0, 0); Grid.SetColumn(size, 3); top.Children.Add(size);
            var copy = Kit.CopyButton("Copy message", () => item.Json); Grid.SetColumn(copy, 5); top.Children.Add(copy);
            card.Children.Add(top);
            // A big message gets its own scrolling box where only the visible lines exist; long lines are cut on screen
            var shown = item.Json.Length > 2_000_000 ? item.Json[..2_000_000] + "\n… (cut)" : item.Json;
            card.Children.Add(CodeView.IsBig(shown) ? new CodeView(shown, true) { Height = 360 } : Kit.Highlighted(shown, true));
            list.Children.Add(Kit.Card(card, 10));
        }
        return new ScrollViewer { Content = list, Name = "grpcMessages" };
    }

    static Control HeaderList(List<(string Name, string Value)> h, string empty)
    {
        if (h.Count == 0) return new TextBlock { Text = empty, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(30) }.Res(TextBlock.ForegroundProperty, "TextTertiary");
        var list = new StackPanel { Margin = new Thickness(16, 6, 16, 14) };
        foreach (var (n, v) in h)
        {
            var row = new Grid { ColumnDefinitions = new ColumnDefinitions("220,*"), Margin = new Thickness(0, 5) };
            row.Children.Add(new TextBlock { Text = n, FontWeight = FontWeight.Medium, FontFamily = (FontFamily)Application.Current!.FindResource("Mono")!, FontSize = 12 });
            var val = new SelectableTextBlock { Text = v, FontFamily = (FontFamily)Application.Current!.FindResource("Mono")!, FontSize = 12, TextWrapping = TextWrapping.Wrap };
            Grid.SetColumn(val, 1); row.Children.Add(val);
            list.Children.Add(row);
            list.Children.Add(Kit.HLine());
        }
        return new ScrollViewer { Content = list };
    }

    // MARK: Invoke

    string Resolve(string text) => s.StoreFor(t).ReplaceIn(text);
    List<(string, string)> Metadata() => G.Metadata.Where(k => k.Enabled && k.Key.Trim().Length > 0).Select(k => (Resolve(k.Key), Resolve(k.Value))).ToList();

    public void Invoke() => _ = session.Invoke(G.Copy(), Resolve(G.Url), Metadata(), Resolve(G.Message));
}
