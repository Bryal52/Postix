using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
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
        var codeB = Kit.Button(null, Icons.Code, "ghost", "Generate Code: Java, Python, JavaScript, Go, C#, Swift…", () => _ = CodeWindow.Show(w, s, t));
        codeB.Name = "generateCode";
        if (Feature.IsOn(Feature.GenerateCode)) actions.Children.Add(codeB);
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
        response = new ResponseView(s, t) { SaveExample = () => _ = w.SaveAsExample(t), Compare = () => _ = w.OpenCompare(t) };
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
        // Typing in the editors changes the tab too: draw the response again only when what it shows changed
        var key = ResponseKey();
        if (rendered && key.Equals(renderedKey)) return;
        rendered = true; renderedKey = key;
        response.Render();
    }

    bool rendered;
    object? renderedKey;

    /// What the response pane shows: the run (also when changed in place), running, the chosen section.
    object ResponseKey()
    {
        var ex = t.Execution;
        return (ex, ex?.Response, ex?.Visualization, ex?.Error, ex?.ScriptError, ex?.Tests.Count, ex?.Logs.Count,
                t.Running != null, t.ResponseSection, t.Pretty);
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
        "Docs" => s.SavedNode(t)?.Desc.Length > 0 ? "•" : null,
        _ => null,
    };

    void RenderSectionTabs()
    {
        var names = new[] { "Params", "Authorization", "Headers", "Body", "Scripts", "Settings", "Docs" }
            .Where(n => (n != "Scripts" || Feature.IsOn(Feature.Scripts)) && (n != "Docs" || Feature.IsOn(Feature.Docs))).ToArray();
        sectionTabs.Content = Kit.Sections(names.Select(n => (n, Badge(n))), t.Section, n => { t.Section = n; RenderSectionTabs(); RenderSection(); });
    }

    void Changed() { s.Changed(t); RenderSectionTabs(); }

    public void ShowSection(string name) { t.Section = name; RenderSectionTabs(); RenderSection(); }

    bool paramsEditing;

    void RenderSection()
    {
        section.Content = t.Section switch
        {
            "Params" => ParamsSection(),
            "Authorization" => AuthSection(),
            "Headers" => HeadersSection(),
            "Body" => BodySection(),
            "Scripts" => Feature.IsOn(Feature.Scripts) ? ScriptsSection() : FeatureUi.Off(Feature.Scripts),
            "Docs" => Feature.IsOn(Feature.Docs) ? DocsUi.RequestDocsSection(s, t) : FeatureUi.Off(Feature.Docs),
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
        // Switched-off types are hidden, except the one this request already uses (a note below says why).
        var types = Enum.GetValues<AuthType>().Where(x => x == a.Type || Feature.ForAuth(x) is not { } f || Feature.IsOn(f)).ToArray();
        var type = new ComboBox { ItemsSource = types.Select(Auth.Title).ToArray(), SelectedIndex = Array.IndexOf(types, a.Type), Width = 220, Name = "authType" };
        var fields = new StackPanel { Spacing = 8 };
        void Fields()
        {
            fields.Children.Clear();
            TextBox Field(string label, string value, Action<string> set, bool secret = false, string hint = "")
            {
                fields.Children.Add(Kit.Text(label, 12, cls: "secondary"));
                var tb = new TextBox { Text = value, PasswordChar = secret ? '•' : '\0', RevealPassword = false, Watermark = hint };
                VariableHover.Attach(tb);
                tb.TextChanged += (_, _) => { set(tb.Text ?? ""); Changed(); };
                fields.Children.Add(tb);
                return tb;
            }
            ComboBox Pick(string label, string[] items, int index, Action<int> set)
            {
                fields.Children.Add(Kit.Text(label, 12, cls: "secondary"));
                var c = new ComboBox { ItemsSource = items, SelectedIndex = index, Width = 260 };
                c.SelectionChanged += (_, _) => { set(Math.Max(0, c.SelectedIndex)); Changed(); };
                fields.Children.Add(c);
                return c;
            }
            void Note(string text) => fields.Children.Add(new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, FontSize = 12 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
            switch (a.Type)
            {
                case AuthType.none: Note("This request doesn't use authorization. Choose a type to add a token or a password."); break;
                case AuthType.bearer: Field("Token", a.Token, v => a.Token = v); break;
                case AuthType.basic: Field("Username", a.Username, v => a.Username = v); Field("Password", a.Password, v => a.Password = v, secret: true); break;
                case AuthType.apikey:
                    Field("Key", a.ApiKey, v => a.ApiKey = v); Field("Value", a.ApiValue, v => a.ApiValue = v);
                    Pick("Add to", new[] { "Header", "Query Params" }, a.ApiInHeader ? 0 : 1, i => a.ApiInHeader = i == 0);
                    break;
                case AuthType.digest:
                    Field("Username", a.Username, v => a.Username = v); Field("Password", a.Password, v => a.Password = v, secret: true);
                    Note("Postix answers the server's 401 challenge (MD5 or SHA-256, qop=auth) and sends the request again.");
                    break;
                case AuthType.awsv4:
                    Field("Access Key", a.AwsAccessKey, v => a.AwsAccessKey = v); Field("Secret Key", a.AwsSecretKey, v => a.AwsSecretKey = v, secret: true);
                    Field("AWS Region", a.AwsRegion, v => a.AwsRegion = v, hint: "us-east-1"); Field("Service Name", a.AwsService, v => a.AwsService = v, hint: "execute-api, s3, …");
                    Field("Session Token", a.AwsSessionToken, v => a.AwsSessionToken = v, secret: true, hint: "optional");
                    Note("The request is signed with AWS Signature v4 on Send, after {{variables}} are filled in.");
                    break;
                case AuthType.oauth2: OAuthFields(fields, a, Field, Pick, Note, Fields); break;
                case AuthType.jwt: JwtFields(fields, a, Field, Pick, Note, Fields); break;
                case AuthType.ntlm:
                    Field("Username", a.Username, v => a.Username = v); Field("Password", a.Password, v => a.Password = v, secret: true);
                    Field("Domain", a.NtlmDomain, v => a.NtlmDomain = v, hint: "optional, e.g. CORP");
                    Field("Workstation", a.NtlmWorkstation, v => a.NtlmWorkstation = v, hint: "optional");
                    Note("Postix answers the server's NTLM challenge (NTLMv2) on one connection, as Windows does.");
                    break;
            }
        }
        type.SelectionChanged += (_, _) => { a.Type = types[Math.Max(0, type.SelectedIndex)]; Fields(); Changed(); };
        panel.Children.Add(Kit.Text("Type", 12, cls: "secondary"));
        panel.Children.Add(type);
        if (Feature.AuthRefusal(a.Type) is { } why) panel.Children.Add(new TextBlock { Text = why, FontSize = 11.5, TextWrapping = TextWrapping.Wrap }.Res(TextBlock.ForegroundProperty, "Amber"));
        panel.Children.Add(fields);
        Fields();
        return panel;
    }

    /// JWT Bearer: algorithm, secret or private key, payload, extra header; signed on Send. "Preview Token" signs now.
    void JwtFields(StackPanel fields, Auth a, Func<string, string, Action<string>, bool, string, TextBox> field,
        Func<string, string[], int, Action<int>, ComboBox> pick, Action<string> note, Action refresh)
    {
        TextBox Multi(string label, string value, Action<string> set, string hint, double height)
        {
            fields.Children.Add(Kit.Text(label, 12, cls: "secondary"));
            var tb = new TextBox { Text = value, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = height, Watermark = hint, FontFamily = new Avalonia.Media.FontFamily("Cascadia Mono, Consolas, Menlo, monospace"), FontSize = 12 };
            VariableHover.Attach(tb);
            tb.TextChanged += (_, _) => { set(tb.Text ?? ""); Changed(); };
            fields.Children.Add(tb);
            return tb;
        }
        var algos = JwtAlgorithms.All;
        pick("Algorithm", algos, Math.Max(0, Array.IndexOf(algos, a.JwtAlgorithm)), i => { a.JwtAlgorithm = algos[i]; refresh(); });
        if (JwtAlgorithms.UsesSecret(a.JwtAlgorithm))
        {
            field("Secret", a.JwtSecret, v => a.JwtSecret = v, true, "the shared secret");
            var b64 = new CheckBox { Content = "Secret is Base64 encoded", IsChecked = a.JwtSecretBase64 };
            b64.IsCheckedChanged += (_, _) => { a.JwtSecretBase64 = b64.IsChecked == true; Changed(); };
            fields.Children.Add(b64);
        }
        else Multi("Private key (PEM)", a.JwtPrivateKey, v => a.JwtPrivateKey = v, "-----BEGIN PRIVATE KEY-----", 96);
        Multi("Payload", a.JwtPayload, v => a.JwtPayload = v, "{ \"sub\": \"…\" }", 96);
        var iat = new CheckBox { Content = "Add \"iat\" (issued at, now) when the payload has none", IsChecked = a.JwtAddIat };
        iat.IsCheckedChanged += (_, _) => { a.JwtAddIat = iat.IsChecked == true; Changed(); };
        fields.Children.Add(iat);
        Multi("Extra header fields (JSON)", a.JwtHeader, v => a.JwtHeader = v, "{ \"kid\": \"key-1\" }", 52);
        pick("Add token to", new[] { "Request Header", "Query Param" }, a.JwtInHeader ? 0 : 1, i => { a.JwtInHeader = i == 0; refresh(); });
        if (a.JwtInHeader) field("Header prefix", a.JwtHeaderPrefix, v => a.JwtHeaderPrefix = v, false, "Bearer");
        else field("Query param name", a.JwtQueryKey, v => a.JwtQueryKey = v, false, "token");
        var preview = new SelectableTextBlock { TextWrapping = TextWrapping.Wrap, FontSize = 12, Name = "jwtPreview" };
        var btn = Kit.Button("Preview Token", null, "ghost", "Sign the token now with the current values");
        btn.Name = "jwtPreviewButton";
        btn.Click += (_, _) =>
        {
            var store = s.StoreFor(t);
            try { preview.Text = Jwt.Token(a, x => store.ReplaceIn(x, new Dictionary<string, string>())); preview.Foreground = Kit.Brush("Text"); }
            catch (Exception e) { preview.Text = e.Message; preview.Foreground = Kit.Brush("Red"); }
        };
        fields.Children.Add(btn);
        fields.Children.Add(preview);
        note("The token is signed on Send, after {{variables}} are filled in.");
    }

    CancellationTokenSource? oauthRunning;

    void OAuthFields(StackPanel fields, Auth a, Func<string, string, Action<string>, bool, string, TextBox> field,
        Func<string, string[], int, Action<int>, ComboBox> pick, Action<string> note, Action refresh)
    {
        // Current token, Get New Access Token, Clear
        var status = new TextBlock { FontSize = 12, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap };
        var get = Kit.Button("Get New Access Token", null, "primary", "Get a token from the server now");
        get.Name = "oauthGet";
        var clear = Kit.Button("Clear", null, "ghost", "Forget the saved token");
        void Status()
        {
            var tok = s.OAuthToken(t);
            if (oauthRunning != null) { status.Text = a.OAuthGrant == OAuthGrant.authorizationCode ? "Waiting for the browser…" : "Getting a token…"; status.Foreground = Kit.Brush("TextSecondary"); }
            else if (tok == null) { status.Text = "No token yet"; status.Foreground = Kit.Brush("TextSecondary"); }
            else if (tok.IsExpired(0)) { status.Text = tok.RefreshToken != null && a.OAuthAutoRefresh ? "Expired: renewed on Send" : "Expired"; status.Foreground = Kit.Brush("Amber"); }
            else
            {
                var left = tok.ExpiresAt is { } e ? (e - DateTime.UtcNow).TotalMinutes : (double?)null;
                status.Text = "Token ready" + (left is { } m ? (m >= 120 ? $" · expires in {m / 60:0} h" : $" · expires in {Math.Max(1, m):0} min") : "") + (tok.RefreshToken != null ? " · can renew" : "");
                status.Foreground = Kit.Brush("Green");
            }
            get.Content = oauthRunning != null ? "Cancel" : "Get New Access Token";
            clear.IsEnabled = tok != null && oauthRunning == null;
        }
        get.Click += async (_, _) =>
        {
            if (oauthRunning != null) { oauthRunning.Cancel(); return; }
            using var cts = new CancellationTokenSource();
            oauthRunning = cts; Status();
            try
            {
                await s.GetNewAccessToken(t, () => Dialogs.Ask(w, "OAuth 2.0", "Signed in? Paste the URL the browser was sent to (or just the code).", "", "Use"), cts.Token);
                w.ShowToast("OAuth 2.0: new access token received");
            }
            catch (OperationCanceledException) { }
            catch (Exception e) { w.ShowToast(e.Message); }
            finally { oauthRunning = null; Status(); }
        };
        clear.Click += (_, _) => { s.ClearOAuthToken(t); Status(); };
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto"), ColumnSpacing = 8 };
        row.Children.Add(status);
        Grid.SetColumn(clear, 1); row.Children.Add(clear);
        Grid.SetColumn(get, 2); row.Children.Add(get);
        var box = new Border { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Padding = new Thickness(12, 8), Child = row };
        box.Res(Border.BackgroundProperty, "Surface").Res(Border.BorderBrushProperty, "Border");
        fields.Children.Add(box);
        Status();

        pick("Grant Type", Enum.GetValues<OAuthGrant>().Select(Auth.Title).ToArray(), (int)a.OAuthGrant, i => { a.OAuthGrant = (OAuthGrant)i; Dispatcher.UIThread.Post(refresh); });
        var code = a.OAuthGrant == OAuthGrant.authorizationCode;
        if (code)
        {
            field("Auth URL", a.OAuthAuthUrl, v => a.OAuthAuthUrl = v, false, "https://example.com/oauth/authorize");
            field("Callback URL", a.OAuthCallbackUrl, v => a.OAuthCallbackUrl = v, false, OAuth2.DefaultCallback);
        }
        field("Access Token URL", a.OAuthTokenUrl, v => a.OAuthTokenUrl = v, false, "https://example.com/oauth/token");
        field("Client ID", a.OAuthClientId, v => a.OAuthClientId = v, false, "");
        field("Client Secret", a.OAuthClientSecret, v => a.OAuthClientSecret = v, true, code && a.OAuthPkce ? "optional with PKCE" : "");
        field("Scope", a.OAuthScope, v => a.OAuthScope = v, false, "e.g. read write");
        if (a.OAuthGrant == OAuthGrant.password)
        {
            field("Username", a.Username, v => a.Username = v, false, "");
            field("Password", a.Password, v => a.Password = v, true, "");
        }
        pick("Client Authentication", new[] { "Send as Basic Auth header", "Send client credentials in body" }, a.OAuthClientAuthHeader ? 0 : 1, i => a.OAuthClientAuthHeader = i == 0);
        field("Header Prefix", a.OAuthHeaderPrefix, v => a.OAuthHeaderPrefix = v, false, "Bearer");
        CheckBox Check(string text, bool on, Action<bool> set)
        {
            var c = new CheckBox { Content = text, IsChecked = on };
            c.IsCheckedChanged += (_, _) => { set(c.IsChecked == true); Changed(); Status(); };
            fields.Children.Add(c);
            return c;
        }
        if (code) Check("Use PKCE (S256)", a.OAuthPkce, v => a.OAuthPkce = v);
        Check("Get or renew the token by itself on Send", a.OAuthAutoRefresh, v => a.OAuthAutoRefresh = v);
        note(code
            ? "The browser opens to sign in; Postix catches the redirect on the Callback URL (a 127.0.0.1 address). The token is stored encrypted, apart from the collection."
            : "The token is stored encrypted, apart from the collection, and sent as \"Authorization: <prefix> <token>\".");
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
                var beautify = Kit.Button("Beautify", null, "ghost", "Format the JSON or XML", () =>
                {
                    if (editor == null) return;
                    if (b.Language == RawLanguage.json) editor.Text = JsonFormat.Pretty(editor.Text ?? "");
                    else if (b.Language == RawLanguage.xml && XmlFormat.Pretty(editor.Text ?? "") is { } x) editor.Text = x;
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
