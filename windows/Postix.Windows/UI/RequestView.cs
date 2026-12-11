using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Postix.Core;

namespace Postix.UI;

/// A request tab: method · URL · Send, its sections (Params, Authorization, Headers, Body, Scripts, Settings) and the response.
public sealed class RequestView : Grid
{
    readonly AppState s;
    readonly Tab t;
    readonly MainWindow w;
    readonly TextBox url = new() { Watermark = "Enter a URL or paste a curl command" };
    readonly ComboBox method = new() { Width = 104, ItemsSource = Methods, IsEditable = false };
    readonly Button send = new() { MinWidth = 86 };
    readonly ContentControl sectionTabs = new();
    readonly ContentControl section = new();
    readonly ResponseView response;
    readonly TextBox name = new() { Watermark = "Untitled Request", FontSize = 14, FontWeight = FontWeight.SemiBold };
    bool syncing;
    static readonly string[] Methods = { "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS" };

    public TextBox UrlBox => url;
    public ResponseView Response => response;

    public RequestView(AppState state, Tab tab, MainWindow window)
    {
        s = state; t = tab; w = window;
        RowDefinitions = new RowDefinitions("Auto,Auto,Auto,*,5,*");
        Margin = new Thickness(0);

        // Name and breadcrumb
        var crumb = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), Margin = new Thickness(16, 12, 16, 0) };
        var col = t.CollectionId is Guid cid ? s.Workspace.Collections.FirstOrDefault(c => c.Id == cid)?.Name : null;
        crumb.Children.Add(new TextBlock { Text = col != null ? col + "  /  " : "", VerticalAlignment = VerticalAlignment.Center, FontSize = 13 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        name.Classes.Add("url");
        name.Text = t.Name;
        name.TextChanged += (_, _) => { if (syncing) return; t.Name = name.Text ?? ""; s.Changed(t); };
        Grid.SetColumn(name, 1);
        crumb.Children.Add(name);
        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        actions.Children.Add(Kit.Button("Save", Icons.Save, null, "Save (Ctrl+S)", () => _ = w.SaveSelected()));
        actions.Children.Add(Kit.CopyButton("Copy as curl", () => Curl.Export(t.Spec)));
        Grid.SetColumn(actions, 2);
        crumb.Children.Add(actions);
        Children.Add(crumb);

        // Method · URL · Send
        var bar = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,1,*,Auto"), Margin = new Thickness(16, 10, 16, 6) };
        var box = new Border { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Child = bar, Margin = new Thickness(16, 10, 16, 6) };
        bar.Margin = new Thickness(0);
        box.Res(Border.BackgroundProperty, "Surface").Res(Border.BorderBrushProperty, "Border");
        method.BorderThickness = new Thickness(0); method.Background = Brushes.Transparent; method.FontWeight = FontWeight.Bold; method.Margin = new Thickness(2);
        method.SelectedItem = Methods.Contains(t.Spec.Method.ToUpperInvariant()) ? t.Spec.Method.ToUpperInvariant() : "GET";
        method.Foreground = Kit.MethodBrush(t.Spec.Method);
        method.SelectionChanged += (_, _) =>
        {
            if (syncing || method.SelectedItem is not string m) return;
            t.Spec.Method = m; method.Foreground = Kit.MethodBrush(m);
            s.Changed(t);
        };
        bar.Children.Add(method);
        var sep = new Border { Width = 1, Margin = new Thickness(0, 6) }.Res(Border.BackgroundProperty, "Border");
        Grid.SetColumn(sep, 1); bar.Children.Add(sep);
        url.Classes.Add("url");
        url.Text = t.Spec.Url;
        VariableHover.Attach(url);
        url.TextChanged += (_, _) => UrlChanged();
        Grid.SetColumn(url, 2); bar.Children.Add(url);
        send.Classes.Add("primary");
        send.Margin = new Thickness(6, 4, 4, 4);
        send.Click += (_, _) => _ = s.Send(t);
        Grid.SetColumn(send, 3); bar.Children.Add(send);
        Grid.SetRow(box, 1);
        Children.Add(box);

        var tabsHost = new Border { Margin = new Thickness(10, 0, 16, 0), Child = sectionTabs, BorderThickness = new Thickness(0, 0, 0, 1) }.Res(Border.BorderBrushProperty, "Border");
        Grid.SetRow(tabsHost, 2);
        Children.Add(tabsHost);
        var scroll = new ScrollViewer { Content = section, Padding = new Thickness(16, 12, 16, 12), HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        Grid.SetRow(scroll, 3);
        Children.Add(scroll);
        var split = new GridSplitter { ResizeDirection = GridResizeDirection.Rows, Background = Brushes.Transparent };
        var line = Kit.HLine(); line.VerticalAlignment = VerticalAlignment.Center;
        var splitHost = new Grid(); splitHost.Children.Add(line); splitHost.Children.Add(split);
        Grid.SetRow(splitHost, 4);
        Children.Add(splitHost);
        response = new ResponseView(s, t);
        Grid.SetRow(response, 5);
        Children.Add(response);

        RenderSectionTabs();
        RenderSection();
        Refresh();
    }

    /// The tab changed from outside (sent, saved, scripts ran): update what depends on it without rebuilding the editors.
    public void Refresh()
    {
        send.Content = t.Running != null ? "Cancel" : "Send";
        send.Classes.Set("danger", t.Running != null);
        ToolTip.SetTip(send, t.Running != null ? "Stop the request" : "Send (Ctrl+Enter)");
        response.Render();
    }

    void UrlChanged()
    {
        if (syncing) return;
        var text = url.Text ?? "";
        // Pasting a curl command fills the whole request
        if (Curl.LooksLikeCurl(text))
        {
            try
            {
                var p = Curl.Parse(text);
                t.Spec = p.Spec;
                syncing = true;
                url.Text = p.Spec.Url;
                method.SelectedItem = Methods.Contains(p.Spec.Method) ? p.Spec.Method : "GET";
                method.Foreground = Kit.MethodBrush(p.Spec.Method);
                syncing = false;
                s.Changed(t);
                RenderSectionTabs(); RenderSection();
                w.ShowToast(p.Warnings.Count > 0 ? "Imported from curl. " + string.Join(" ", p.Warnings) : "Imported from curl");
                return;
            }
            catch (Exception e) { w.ShowToast("Could not read the curl command: " + e.Message); }
        }
        t.Spec.Url = text;
        s.Changed(t);
        RenderSectionTabs();
        if (t.Section == "Params" && !paramsEditing) RenderSection();
    }

    // MARK: Sections

    string? Badge(string name) => name switch
    {
        "Params" => Query.Parse(t.Spec.Url).Count is var n && n > 0 ? n.ToString() : null,
        "Authorization" => t.Spec.Auth.Type != AuthType.none ? "•" : null,
        "Headers" => t.Spec.Headers.Count(h => h.Enabled && h.Key.Length > 0) is var n && n > 0 ? n.ToString() : null,
        "Body" => t.Spec.Body.Mode != BodyMode.none ? "•" : null,
        "Scripts" => !t.Scripts.IsEmpty ? "•" : null,
        _ => null,
    };

    void RenderSectionTabs()
    {
        var names = new[] { "Params", "Authorization", "Headers", "Body", "Scripts", "Settings" };
        sectionTabs.Content = Kit.Sections(names.Select(n => (n, Badge(n))), t.Section, n => { t.Section = n; RenderSectionTabs(); RenderSection(); });
    }

    void Changed() { s.Changed(t); RenderSectionTabs(); }

    bool paramsEditing;

    void RenderSection()
    {
        section.Content = t.Section switch
        {
            "Params" => ParamsSection(),
            "Authorization" => AuthSection(),
            "Headers" => HeadersSection(),
            "Body" => BodySection(),
            "Scripts" => ScriptsSection(),
            _ => SettingsSection(),
        };
    }

    Control ParamsSection()
    {
        var rows = Query.Parse(t.Spec.Url);
        var panel = new StackPanel { Spacing = 8 };
        panel.Children.Add(Kit.Text("Query Params", 12.5, FontWeight.SemiBold, "secondary"));
        panel.Children.Add(new KvTable(rows, () =>
        {
            paramsEditing = true;
            var next = Query.Build(t.Spec.Url, rows);
            syncing = true; url.Text = next; syncing = false;
            t.Spec.Url = next;
            Changed();
            paramsEditing = false;
        }));
        return panel;
    }

    Control AuthSection()
    {
        var a = t.Spec.Auth;
        var panel = new StackPanel { Spacing = 10, MaxWidth = 640, HorizontalAlignment = HorizontalAlignment.Left };
        var type = new ComboBox { ItemsSource = new[] { "No Auth", "Bearer Token", "Basic Auth", "API Key" }, SelectedIndex = (int)a.Type, Width = 220 };
        var fields = new StackPanel { Spacing = 8 };
        void Fields()
        {
            fields.Children.Clear();
            TextBox Field(string label, string value, Action<string> set, bool secret = false)
            {
                fields.Children.Add(Kit.Text(label, 12, cls: "secondary"));
                var tb = new TextBox { Text = value, PasswordChar = secret ? '•' : '\0', RevealPassword = false };
                VariableHover.Attach(tb);
                tb.TextChanged += (_, _) => { set(tb.Text ?? ""); Changed(); };
                fields.Children.Add(tb);
                return tb;
            }
            switch (a.Type)
            {
                case AuthType.none: fields.Children.Add(new TextBlock { Text = "This request doesn't use authorization. Choose a type to add a token or a password.", TextWrapping = TextWrapping.Wrap }.Res(TextBlock.ForegroundProperty, "TextSecondary")); break;
                case AuthType.bearer: Field("Token", a.Token, v => a.Token = v); break;
                case AuthType.basic: Field("Username", a.Username, v => a.Username = v); Field("Password", a.Password, v => a.Password = v, secret: true); break;
                case AuthType.apikey:
                    Field("Key", a.ApiKey, v => a.ApiKey = v); Field("Value", a.ApiValue, v => a.ApiValue = v);
                    var where = new ComboBox { ItemsSource = new[] { "Header", "Query Params" }, SelectedIndex = a.ApiInHeader ? 0 : 1, Width = 220 };
                    where.SelectionChanged += (_, _) => { a.ApiInHeader = where.SelectedIndex == 0; Changed(); };
                    fields.Children.Add(Kit.Text("Add to", 12, cls: "secondary")); fields.Children.Add(where);
                    break;
            }
        }
        type.SelectionChanged += (_, _) => { a.Type = (AuthType)Math.Max(0, type.SelectedIndex); Fields(); Changed(); };
        panel.Children.Add(Kit.Text("Type", 12, cls: "secondary"));
        panel.Children.Add(type);
        panel.Children.Add(fields);
        Fields();
        return panel;
    }

    Control HeadersSection()
    {
        var panel = new StackPanel { Spacing = 8 };
        panel.Children.Add(new KvTable(t.Spec.Headers, Changed));
        var auto = Http.AutoHeaders(t.Spec);
        if (auto.Count > 0)
        {
            panel.Children.Add(Kit.Text("Added automatically when sent", 12, FontWeight.SemiBold, "secondary"));
            var list = new StackPanel { Spacing = 2 };
            foreach (var h in auto)
            {
                var g = new Grid { ColumnDefinitions = new ColumnDefinitions($"{KvTable.KeyWidth + 34},*") };
                g.Children.Add(new TextBlock { Text = h.Name, Margin = new Thickness(42, 0, 0, 0), FontSize = 12.5 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
                var v = new TextBlock { Text = h.Value, FontSize = 12.5, TextTrimming = TextTrimming.CharacterEllipsis }.Res(TextBlock.ForegroundProperty, "TextTertiary");
                Grid.SetColumn(v, 1); g.Children.Add(v);
                list.Children.Add(g);
            }
            panel.Children.Add(list);
        }
        return panel;
    }

    Control BodySection()
    {
        var b = t.Spec.Body;
        var panel = new StackPanel { Spacing = 10 };
        var modes = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14 };
        var content = new ContentControl();
        foreach (var (mode, label) in new[] { (BodyMode.none, "none"), (BodyMode.formdata, "form-data"), (BodyMode.urlencoded, "x-www-form-urlencoded"), (BodyMode.raw, "raw"), (BodyMode.binary, "binary"), (BodyMode.graphql, "GraphQL") })
        {
            var r = new RadioButton { Content = label, GroupName = "body-" + t.Id, IsChecked = b.Mode == mode, FontSize = 12.5 };
            r.IsCheckedChanged += (_, _) => { if (r.IsChecked == true && b.Mode != mode) { b.Mode = mode; content.Content = BodyEditor(); Changed(); } };
            modes.Children.Add(r);
        }
        panel.Children.Add(modes);
        content.Content = BodyEditor();
        panel.Children.Add(content);
        return panel;
    }

    Control BodyEditor()
    {
        var b = t.Spec.Body;
        switch (b.Mode)
        {
            case BodyMode.none:
                return new TextBlock { Text = "This request has no body.", Margin = new Thickness(0, 6) }.Res(TextBlock.ForegroundProperty, "TextSecondary");
            case BodyMode.urlencoded: return new KvTable(b.Urlencoded, Changed);
            case BodyMode.formdata: return new KvTable(b.Form, Changed, files: true);
            case BodyMode.binary:
            {
                var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                var path = new TextBox { Text = b.BinaryPath, Width = 460, Watermark = "Path to a file (read on Send)" };
                path.TextChanged += (_, _) => { b.BinaryPath = path.Text ?? ""; Changed(); };
                var pick = Kit.Button("Choose…", click: async () =>
                {
                    var f = await w.StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions { AllowMultiple = false });
                    if (f.FirstOrDefault()?.TryGetLocalPath() is { } p) path.Text = p;
                });
                row.Children.Add(path); row.Children.Add(pick);
                return row;
            }
            case BodyMode.graphql:
            {
                var g = new StackPanel { Spacing = 6 };
                g.Children.Add(Kit.Text("Query", 12, cls: "secondary"));
                g.Children.Add(Code(b.GraphqlQuery, v => b.GraphqlQuery = v, "query { … }", 160));
                g.Children.Add(Kit.Text("Variables (JSON)", 12, cls: "secondary"));
                g.Children.Add(Code(b.GraphqlVariables, v => b.GraphqlVariables = v, "{ }", 90));
                return g;
            }
            default:
            {
                var g = new StackPanel { Spacing = 6 };
                var top = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                var lang = new ComboBox { ItemsSource = new[] { "JSON", "Text", "JavaScript", "HTML", "XML" }, SelectedIndex = (int)b.Language, MinHeight = 28, FontSize = 12 };
                lang.SelectionChanged += (_, _) => { b.Language = (RawLanguage)Math.Max(0, lang.SelectedIndex); Changed(); };
                TextBox? editor = null;
                var beautify = Kit.Button("Beautify", null, "ghost", "Format the JSON", () =>
                {
                    if (b.Language == RawLanguage.json && editor != null) editor.Text = JsonFormat.Pretty(editor.Text ?? "");
                });
                top.Children.Add(lang); top.Children.Add(beautify);
                g.Children.Add(top);
                editor = Code(b.Raw, v => b.Raw = v, b.Language == RawLanguage.json ? "{\n  \"key\": \"value\"\n}" : "", 220);
                g.Children.Add(editor);
                return g;
            }
        }
    }

    TextBox Code(string text, Action<string> set, string hint, double minHeight)
    {
        var tb = new TextBox { Text = text, Watermark = hint, MinHeight = minHeight };
        tb.Classes.Add("code");
        VariableHover.Attach(tb);
        tb.TextChanged += (_, _) => { set(tb.Text ?? ""); Changed(); };
        return tb;
    }

    Control ScriptsSection()
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("160,*") };
        var list = new StackPanel { Spacing = 2, Margin = new Thickness(0, 0, 12, 0) };
        var editorHost = new ContentControl();
        void Show()
        {
            list.Children.Clear();
            foreach (var n in new[] { "Pre-request", "Post-response" })
            {
                var code = n == "Pre-request" ? t.Scripts.Pre : t.Scripts.Post;
                var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
                row.Children.Add(Kit.Text(n, 12.5));
                if (!string.IsNullOrWhiteSpace(code)) { var dot = new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(3) }.Res(Border.BackgroundProperty, "Green"); Grid.SetColumn(dot, 1); row.Children.Add(dot); }
                var b = new Button { Content = row };
                b.Classes.Add("row");
                if (t.ScriptSection == n) b.Classes.Add("selected");
                b.Click += (_, _) => { t.ScriptSection = n; Show(); };
                list.Children.Add(b);
            }
            var pre = t.ScriptSection == "Pre-request";
            editorHost.Content = Code(pre ? t.Scripts.Pre : t.Scripts.Post, v => { if (pre) t.Scripts.Pre = v; else t.Scripts.Post = v; },
                pre ? "Your script goes here. We're ready! 🚀" : "Your tests go here. Bring it on! 🎯", 260);
        }
        Show();
        g.Children.Add(list);
        Grid.SetColumn(editorHost, 1);
        g.Children.Add(editorHost);
        return g;
    }

    Control SettingsSection()
    {
        var st = t.Spec.Settings;
        var panel = new StackPanel { Spacing = 12, MaxWidth = 640, HorizontalAlignment = HorizontalAlignment.Left };
        var ssl = new CheckBox { Content = "Verify SSL certificates", IsChecked = st.VerifySsl };
        ssl.IsCheckedChanged += (_, _) => { st.VerifySsl = ssl.IsChecked == true; Changed(); };
        var redirects = new CheckBox { Content = "Follow redirects (the Authorization header is dropped when the site changes)", IsChecked = st.FollowRedirects };
        redirects.IsCheckedChanged += (_, _) => { st.FollowRedirects = redirects.IsChecked == true; Changed(); };
        var timeoutRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var timeout = new TextBox { Text = st.TimeoutMs?.ToString() ?? "", Watermark = "30000", Width = 110 };
        timeout.TextChanged += (_, _) => { st.TimeoutMs = int.TryParse(timeout.Text, out var v) && v > 0 ? v : null; Changed(); };
        timeoutRow.Children.Add(Kit.Text("Timeout", 13)); timeoutRow.Children.Add(timeout); timeoutRow.Children.Add(Kit.Text("ms", 13, cls: "secondary"));
        panel.Children.Add(ssl); panel.Children.Add(redirects); panel.Children.Add(timeoutRow);
        return panel;
    }
}

/// Query string ⇄ rows, keeping {{variables}} and the order as typed.
public static class Query
{
    public static List<KV> Parse(string url)
    {
        var q = url.IndexOf('?');
        if (q < 0) return new();
        var hash = url.IndexOf('#', q);
        var part = hash < 0 ? url[(q + 1)..] : url[(q + 1)..hash];
        return part.Split('&', StringSplitOptions.RemoveEmptyEntries).Select(p =>
        {
            var eq = p.IndexOf('=');
            return eq < 0 ? new KV(Decode(p), "") : new KV(Decode(p[..eq]), Decode(p[(eq + 1)..]));
        }).ToList();
    }

    static string Decode(string s) { try { return Uri.UnescapeDataString(s.Replace('+', ' ')); } catch { return s; } }
    static string Encode(string s) => Vars.Token.IsMatch(s) ? s : Uri.EscapeDataString(s).Replace("%7B", "{").Replace("%7D", "}");

    public static string Build(string url, List<KV> rows)
    {
        var q = url.IndexOf('?');
        var hash = url.IndexOf('#');
        var fragment = hash >= 0 ? url[hash..] : "";
        var head = q >= 0 ? url[..q] : hash >= 0 ? url[..hash] : url;
        var parts = rows.Where(r => r.Enabled && (r.Key.Length > 0 || r.Value.Length > 0)).Select(r => Encode(r.Key) + (r.Value.Length > 0 || url.Contains(r.Key + "=") ? "=" + Encode(r.Value) : "")).ToList();
        return head + (parts.Count > 0 ? "?" + string.Join("&", parts) : "") + fragment;
    }
}
