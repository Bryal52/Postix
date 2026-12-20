using System.Text;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Postix.Core;

namespace Postix.UI;

/// The window: rail | sidebar | tabs and the open tab, with the bug button in the bottom-right corner.
public sealed partial class MainWindow : Window
{
    readonly AppState s;
    string sidebarMode = "Collections";
    readonly HashSet<Guid> expanded = new();
    readonly Border sidebarHost = new();
    readonly ContentControl body = new();
    readonly StackPanel tabRow = new() { Orientation = Orientation.Horizontal, Spacing = 1 };
    readonly ScrollViewer tabScroll;
    ComboBox? envPicker;
    readonly Border toast = new() { IsVisible = false, CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 8), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 18) };
    RequestView? requestView;
    readonly ColumnDefinition sidebarColumn;
    public BugButton Bug { get; }
    public string SidebarMode { get => sidebarMode; set { sidebarMode = value; RenderSidebar(); } }
    public HashSet<Guid> Expanded => expanded;
    IDisposable? toastTimer;
    readonly Grid workspaceRoot;
    public LockScreen LockView { get; }
    public bool IsLocked { get; private set; }
    bool asking;

    public MainWindow(AppState state)
    {
        s = state;
        Title = "Postix";
        Width = s.Settings.Width; Height = s.Settings.Height;
        MinWidth = 900; MinHeight = 560;
        try { Icon = new WindowIcon(Avalonia.Platform.AssetLoader.Open(new Uri("avares://Postix/Assets/postix.ico"))); } catch { }
        BracketWrap.Install();
        VariableHover.Provider = name => s.VariableInfo(name, s.Selected);
        foreach (var c in s.Workspace.Collections.Take(1)) expanded.Add(c.Id);

        sidebarColumn = new ColumnDefinition(s.Settings.SidebarWidth, GridUnitType.Pixel) { MinWidth = 220, MaxWidth = 480 };
        var root = new Grid { ColumnDefinitions = new ColumnDefinitions { new(64, GridUnitType.Pixel), sidebarColumn, new(1, GridUnitType.Pixel), new(1, GridUnitType.Star) } };
        root.Children.Add(Rail());
        sidebarHost.Res(Border.BackgroundProperty, "Sidebar");
        Grid.SetColumn(sidebarHost, 1);
        root.Children.Add(sidebarHost);
        var split = new GridSplitter { ResizeDirection = GridResizeDirection.Columns, Width = 1 };
        split.DragCompleted += (_, _) => { s.Settings.SidebarWidth = sidebarColumn.ActualWidth; s.TabsEdited(); };
        Grid.SetColumn(split, 2);
        root.Children.Add(split);

        var main = new Grid { RowDefinitions = new RowDefinitions("Auto,1,*") };
        var top = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), Height = 44 };
        top.Res(Panel.BackgroundProperty, "Chrome");
        var plus = Kit.Button(null, Icons.Plus, "ghost", "New tab: HTTP or gRPC request (Ctrl+T: HTTP)");
        plus.Name = "newTabPlus";
        // "+" asks which kind of request; Ctrl+T (below) still makes an HTTP tab at once.
        var newTabFlyout = new Flyout { Placement = PlacementMode.BottomEdgeAlignedLeft };
        // Built on each click, so switches in Settings → Features show at once; with gRPC off "+" opens HTTP directly.
        plus.Click += (_, _) =>
        {
            if (!Feature.IsOn(Feature.Grpc)) { s.NewTab(); return; }
            newTabFlyout.Content = new NewTabMenu(s, () => newTabFlyout.Hide());
            newTabFlyout.ShowAt(plus);
        };
        plus.VerticalAlignment = VerticalAlignment.Center; plus.Margin = new Thickness(4, 6, 4, 0);
        var strip = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Bottom };
        strip.Children.Add(tabRow);
        strip.Children.Add(plus);
        tabScroll = new ScrollViewer { Content = strip, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, Margin = new Thickness(6, 0, 0, 0) };
        top.Children.Add(tabScroll);
        var env = EnvironmentPicker();
        Grid.SetColumn(env, 1);
        top.Children.Add(env);
        main.Children.Add(top);
        var line = Kit.HLine(); Grid.SetRow(line, 1); main.Children.Add(line);

        var bodyLayer = new Grid();
        body.Res(ContentControl.BackgroundProperty, "Page");
        bodyLayer.Children.Add(body);
        Bug = new BugButton(s, OpenBugReport);
        Bug.IsVisible = Feature.IsOn(Feature.BugReport);
        bodyLayer.Children.Add(Bug);
        bodyLayer.Children.Add(new NetworkModeHint(NetworkModeController.Shared));
        toast.Res(Border.BackgroundProperty, "Text");
        toast.Child = new TextBlock { FontSize = 12.5, TextWrapping = TextWrapping.Wrap, MaxWidth = 560 }.Res(TextBlock.ForegroundProperty, "Page");
        bodyLayer.Children.Add(toast);
        Grid.SetRow(bodyLayer, 2);
        main.Children.Add(bodyLayer);
        Grid.SetColumn(main, 3);
        root.Children.Add(main);
        workspaceRoot = root;
        LockView = new LockScreen(Unlock) { IsVisible = false };
        Content = layers = new Grid { Children = { root, LockView } };
        if (s.Settings.AppLockFeature && s.Settings.AppLock) Lock();
        VariableHover.AddUndefined = (box, name) => _ = AddUndefinedVariable(name);
        VariableHover.SetAsVariable = (tb, start, length) => _ = SetAsVariable(tb, start, length);
        Opened += (_, _) => { if (IsLocked) _ = Unlock(); };
        WatchSession();

        s.WorkspaceChanged += () => { RenderSidebar(); RefreshEnvPicker(); };
        // Switching tabs changes only which sidebar row is highlighted: no rebuild of the tree
        s.TabsChanged += () => { RenderTabs(); RenderBody(); UpdateSidebarSelection(); };
        s.HistoryChanged += () => { if (sidebarMode == "History") RenderSidebar(); };
        s.TabUpdated += t => { if (t == s.Selected) requestView?.Refresh(); RenderTabs(); };
        s.Toast += ShowToast;
        ActualThemeVariantChanged += (_, _) => { RenderSidebar(); RenderTabs(); RenderBody(); };
        Closing += (_, _) => { s.Settings.Width = Width; s.Settings.Height = Height; s.SaveNow(); s.StopAllMockServers(); };

        KeyBindings.Add(new KeyBinding { Gesture = new KeyGesture(Key.Enter, KeyModifiers.Control), Command = new Cmd(() => { if (IsLocked || s.Selected?.Kind != TabKind.Request) return; if (body.Content is GrpcView gv) gv.Invoke(); else _ = s.Send(s.Selected); }) });
        KeyBindings.Add(new KeyBinding { Gesture = new KeyGesture(Key.S, KeyModifiers.Control), Command = new Cmd(() => { if (!IsLocked) _ = SaveSelected(); }) });
        KeyBindings.Add(new KeyBinding { Gesture = new KeyGesture(Key.G, KeyModifiers.Control | KeyModifiers.Shift), Command = new Cmd(() => { if (!IsLocked && Feature.IsOn(Feature.Grpc)) s.NewGrpcTab(); }) });
        KeyBindings.Add(new KeyBinding { Gesture = new KeyGesture(Key.T, KeyModifiers.Control), Command = new Cmd(() => { if (!IsLocked) s.NewTab(); }) });
        KeyBindings.Add(new KeyBinding { Gesture = new KeyGesture(Key.W, KeyModifiers.Control), Command = new Cmd(() => { if (!IsLocked && s.Selected != null) _ = CloseTab(s.Selected); }) });
        KeyBindings.Add(new KeyBinding { Gesture = new KeyGesture(Key.L, KeyModifiers.Control | KeyModifiers.Shift), Command = new Cmd(() => { if (s.Settings.AppLockFeature && s.Settings.AppLock) Lock(); }) });
        KeyBindings.Add(new KeyBinding { Gesture = new KeyGesture(Key.K, KeyModifiers.Control), Command = new Cmd(() => { if (!IsLocked && Feature.IsOn(Feature.Search)) ToggleSearch(); }) });

        // A switch in Settings → Features: save it and redraw what it shows or hides.
        Action<string> flagChanged = _ => Dispatcher.UIThread.Post(() => { s.TabsEdited(); RefreshFeatures(); });
        Feature.Changed += flagChanged;
        Closed += (_, _) => Feature.Changed -= flagChanged;
        RenderSidebar(); RenderTabs(); RenderBody();
        if (s.Problems.Count > 0) Dispatcher.UIThread.Post(() => ShowToast(string.Join("\n", s.Problems)), DispatcherPriority.Background);
    }

    sealed class Cmd(Action run) : System.Windows.Input.ICommand
    {
        public event EventHandler? CanExecuteChanged { add { } remove { } }
        public bool CanExecute(object? p) => true;
        public void Execute(object? p) => run();
    }

    public void ShowToast(string text)
    {
        ((TextBlock)toast.Child!).Text = text;
        toast.IsVisible = true;
        toastTimer?.Dispose();
        toastTimer = DispatcherTimer.RunOnce(() => toast.IsVisible = false, TimeSpan.FromSeconds(text.Length > 80 ? 7 : 3));
    }

    public async Task SaveSelected()
    {
        if (s.Selected is not { Kind: TabKind.Request } t) return;
        if (s.Save(t)) { ShowToast("Saved"); return; }
        var r = await Dialogs.SaveAs(this, s.Workspace, t.Title);
        if (r is { } x) { s.SaveAs(t, x.name, x.c, x.folder); ShowToast($"Saved to {x.c.Name}"); }
    }

    public BugReportWindow? LastBugReport { get; private set; }

    public void OpenBugReport()
    {
        Bug.MarkSeen();
        LastBugReport = new BugReportWindow(s, this);
        _ = LastBugReport.ShowDialog(this);
    }

    // MARK: Rail

    Control Rail()
    {
        var panel = new DockPanel { LastChildFill = false };
        panel.Res(Panel.BackgroundProperty, "Rail");
        var topItems = new StackPanel { Spacing = 4, Margin = new Thickness(0, 10, 0, 0), HorizontalAlignment = HorizontalAlignment.Center };
        foreach (var (name, icon) in new[] { ("Collections", Icons.Collections), ("Environments", Icons.Environments), ("History", Icons.History) })
        {
            var content = new StackPanel { Spacing = 3, HorizontalAlignment = HorizontalAlignment.Center };
            content.Children.Add(new PathIcon { Data = Geometry.Parse(icon), Width = 18, Height = 18, HorizontalAlignment = HorizontalAlignment.Center });
            content.Children.Add(new TextBlock { Text = name, FontSize = 9, HorizontalAlignment = HorizontalAlignment.Center });
            var b = new Button { Content = content, Tag = name };
            b.Classes.Add("rail");
            if (name == sidebarMode) b.Classes.Add("selected");
            b.Click += (_, _) =>
            {
                sidebarMode = name;
                foreach (var c in topItems.Children.OfType<Button>()) c.Classes.Set("selected", (string)c.Tag! == name);
                RenderSidebar();
            };
            topItems.Children.Add(b);
        }
        DockPanel.SetDock(topItems, Dock.Top);
        panel.Children.Add(topItems);

        var bottom = new StackPanel { Spacing = 4, Margin = new Thickness(0, 0, 0, 12), HorizontalAlignment = HorizontalAlignment.Center };
        var import = Kit.Button(null, Icons.Import, "rail", "Import: Postman, OpenAPI/Swagger, Insomnia, HAR or curl", () => _ = Import());
        var theme = Kit.Button(null, Icons.Theme, "rail", ThemeTip());
        theme.Click += (_, _) =>
        {
            s.Settings.Theme = s.Settings.Theme switch { "System" => "Light", "Light" => "Dark", _ => "System" };
            App.ApplyTheme(s.Settings.Theme);
            ToolTip.SetTip(theme, ThemeTip());
            s.TabsEdited();
        };
        lockButton = Kit.Button(null, Icons.Lock, "rail", "Lock Postix with " + WindowsHello.Name);
        lockButton.Click += (_, _) => LockMenu().ShowAt(lockButton);
        lockButton.IsVisible = s.Settings.AppLockFeature;
        var settings = Kit.Button(null, Icons.Settings, "rail", "Settings: features, certificates & proxy", () => _ = OpenFeatures());
        bottom.Children.Add(import);
        bottom.Children.Add(lockButton);
        bottom.Children.Add(settings);
        bottom.Children.Add(theme);
        DockPanel.SetDock(bottom, Dock.Bottom);
        panel.Children.Add(bottom);
        return panel;
    }

    // MARK: Adding variables

    /// Right-click on an undefined {{name}} → "Add variable…".
    public async Task AddUndefinedVariable(string name)
    {
        if (await Dialogs.AskVariable(this, "Add variable", name, "", s.VariableTargets(s.Selected)) is not { } a) return;
        s.SetVariable(a.name, a.value, a.target);
        ShowToast("Saved {{" + a.name + "}} in " + a.target.Title);
    }

    /// The selected text becomes a variable's value and is replaced by {{name}}.
    public async Task SetAsVariable(TextBox tb, int start, int length)
    {
        var text = tb.Text ?? "";
        if (length <= 0 || start < 0 || start + length > text.Length) return;
        var value = text.Substring(start, length);
        if (await Dialogs.AskVariable(this, "Set as variable", VariableHint.SuggestName(text[..start]), value, s.VariableTargets(s.Selected)) is not { } a) return;
        s.SetVariable(a.name, a.value, a.target);
        var token = "{{" + a.name + "}}";
        tb.Text = text[..start] + token + text[(start + length)..];
        tb.CaretIndex = start + token.Length;
        ShowToast("Saved {{" + a.name + "}} in " + a.target.Title);
    }

    // MARK: Features

    Button lockButton = null!;
    public FeaturesWindow? Features { get; private set; }

    public async Task OpenFeatures() => await OpenSettings("Features");

    public async Task OpenSettings(string section)
    {
        Features = new FeaturesWindow(s, this, section);
        await Features.ShowDialog(this);
        Features = null;
    }

    /// The switches in Settings → Features changed: menus and the lock button follow.
    public void RefreshFeatures()
    {
        lockButton.IsVisible = s.Settings.AppLockFeature;
        Bug.IsVisible = Feature.IsOn(Feature.BugReport);
        if (modePill != null) modePill.IsVisible = Feature.IsOn(Feature.NetworkMode);
        if (!Feature.IsOn(Feature.MockServer)) s.StopAllMockServers();
        if (!Feature.IsOn(Feature.Search)) CloseSearchIfOpen();
        RenderSidebar(); RenderTabs(); RenderBody();
    }

    NetworkModePill? modePill;

    // MARK: Lock

    MenuFlyout LockMenu()
    {
        var m = new MenuFlyout { Placement = PlacementMode.RightEdgeAlignedBottom };
        var toggle = new MenuItem { Header = "Lock Postix with " + WindowsHello.Name, ToggleType = MenuItemToggleType.CheckBox, IsChecked = s.Settings.AppLock };
        toggle.Click += (_, _) => _ = SetLock(!s.Settings.AppLock);
        var now = new MenuItem { Header = "Lock Now", InputGesture = new KeyGesture(Key.L, KeyModifiers.Control | KeyModifiers.Shift), IsEnabled = s.Settings.AppLock };
        now.Click += (_, _) => Lock();
        m.Items.Add(toggle);
        m.Items.Add(now);
        return m;
    }

    /// Turning the lock on (or off) asks Windows Hello first, so it can't lock out someone who can't pass it.
    public async Task SetLock(bool on)
    {
        var (ok, message) = await WindowsHello.Authenticate(this, on ? "turn on the lock" : "turn off the lock");
        if (!ok) { if (message != null) ShowToast(message); return; }
        s.Settings.AppLock = on;
        s.TabsEdited();
        Log.Info("app", on ? "App lock turned on" : "App lock turned off");
        ShowToast(on ? "Postix will ask for " + WindowsHello.Name + " at start, after sleep and when Windows locks" : "Lock turned off");
    }

    public void Lock()
    {
        if (IsLocked) return;
        IsLocked = true;
        workspaceRoot.IsVisible = false;
        CloseSearch();
        LockView.Show(null);
        LockView.IsVisible = true;
        foreach (var w in OwnedWindows.ToList()) w.Close();
        Log.Info("app", "Locked");
    }

    public async Task Unlock()
    {
        if (!IsLocked || asking) return;
        asking = true;
        try
        {
            var (ok, message) = await WindowsHello.Authenticate(this, "unlock Postix");
            if (!ok) { LockView.Show(message); return; }
            IsLocked = false;
            LockView.IsVisible = false;
            workspaceRoot.IsVisible = true;
            Log.Info("app", "Unlocked");
        }
        finally { asking = false; }
    }

    /// Locks when Windows locks or the PC goes to sleep.
    void WatchSession()
    {
        if (!OperatingSystem.IsWindows()) return;
        Microsoft.Win32.SystemEvents.SessionSwitch += (_, e) =>
        {
            if (e.Reason == Microsoft.Win32.SessionSwitchReason.SessionLock) Dispatcher.UIThread.Post(() => { if (s.Settings.AppLockFeature && s.Settings.AppLock) Lock(); });
        };
        Microsoft.Win32.SystemEvents.PowerModeChanged += (_, e) =>
        {
            if (e.Mode == Microsoft.Win32.PowerModes.Suspend) Dispatcher.UIThread.Post(() => { if (s.Settings.AppLockFeature && s.Settings.AppLock) Lock(); });
        };
    }

    string ThemeTip() => $"Theme: {s.Settings.Theme} (click to switch)";

    async Task Import()
    {
        var text = await Dialogs.OpenText(this, "Import");
        if (text == null) return;
        await ImportText(text);
    }

    /// Imports text; a file locked with a password asks for it first.
    public async Task<string> ImportText(string text)
    {
        string message;
        try
        {
            if (PasswordFile.IsLocked(text))
            {
                var pw = await Dialogs.AskPassword(this, "This file is locked with a password", "Enter the password it was exported with.", false);
                if (pw == null) { ShowToast(message = "Not imported: no password"); return message; }
                text = Encoding.UTF8.GetString(PasswordFile.Unlock(text, pw));
            }
            message = s.Import(text);
        }
        catch (Exception e) { message = "Could not import: " + e.Message; }
        ShowToast(message);
        return message;
    }

    /// The Postman JSON locked with a password: safe to send or keep as a backup.
    async Task ExportLocked(string what, string fileName, string json)
    {
        var pw = await Dialogs.AskPassword(this, "Export with a password", $"The {what} is encrypted (AES-256). Without the password nobody can open the file, so keep it somewhere safe.", true);
        if (pw == null) return;
        var text = PasswordFile.Lock(Encoding.UTF8.GetBytes(json), pw);
        if (await Dialogs.SaveText(this, "Export with a password", PasswordFile.LockedFileName(fileName), text)) ShowToast("Exported, locked with a password");
    }

    // MARK: Environment picker

    Control EnvironmentPicker()
    {
        envPicker = new ComboBox { MinWidth = 180, Margin = new Thickness(10, 0, 4, 0), VerticalAlignment = VerticalAlignment.Center };
        envPicker.SelectionChanged += (_, _) =>
        {
            if (refreshingEnv) return;
            var i = envPicker.SelectedIndex;
            var id = i <= 0 || i > s.Workspace.Environments.Count ? (Guid?)null : s.Workspace.Environments[i - 1].Id;
            if (id != s.Workspace.ActiveEnvironmentId) s.SetActiveEnvironment(id);
        };
        var eye = Kit.Button(null, Icons.Eye, "ghost", "Open the active environment", () =>
        {
            if (s.Workspace.ActiveEnvironment is { } e) s.OpenSpecial(TabKind.Environment, e.Id, e.Name);
            else s.OpenSpecial(TabKind.Globals, null, "Globals");
        });
        RefreshEnvPicker();
        var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) };
        modePill = new NetworkModePill(NetworkModeController.Shared) { IsVisible = Feature.IsOn(Feature.NetworkMode) };
        row.Children.Add(modePill);
        row.Children.Add(envPicker);
        row.Children.Add(eye);
        return row;
    }

    bool refreshingEnv;
    void RefreshEnvPicker()
    {
        if (envPicker == null) return;
        refreshingEnv = true;
        envPicker.ItemsSource = new[] { "No Environment" }.Concat(s.Workspace.Environments.Select(e => e.Name)).ToList();
        envPicker.SelectedIndex = s.Workspace.Environments.FindIndex(e => e.Id == s.Workspace.ActiveEnvironmentId) + 1;
        refreshingEnv = false;
    }

    // MARK: Tabs

    /// Built tab chips, reused while nothing they show has changed (a keystroke used to rebuild all 120).
    readonly Dictionary<Tab, (string Key, Control Chip)> chipCache = new();

    string ChipKey(Tab t) => string.Join("\u0001", t == s.Selected, t.Unsaved, t.Title, t.Kind, t.Spec.Method, t.Spec.Url, t.Spec.IsGrpc,
        t.Kind == TabKind.Example && t.TargetId is Guid eid ? s.Workspace.Example(eid)?.example.Status : null, ActualThemeVariant);

    void RenderTabs()
    {
        var chips = new List<Control>(s.Tabs.Count);
        foreach (var t in s.Tabs)
        {
            var key = ChipKey(t);
            if (!chipCache.TryGetValue(t, out var c) || c.Key != key) chipCache[t] = c = (key, TabChip(t));
            chips.Add(c.Chip);
        }
        foreach (var gone in chipCache.Keys.Where(t => !s.Tabs.Contains(t)).ToList()) chipCache.Remove(gone);
        var changedAt = Enumerable.Range(0, chips.Count).Where(k => k >= tabRow.Children.Count || !ReferenceEquals(tabRow.Children[k], chips[k])).ToList();
        if (tabRow.Children.Count == chips.Count && changedAt.All(k => chips[k].Parent == null))
        {
            // Same tabs in the same order: swap in only the chips that were rebuilt
            foreach (var k in changedAt) tabRow.Children[k] = chips[k];
        }
        else
        {
            tabRow.Children.Clear();
            tabRow.Children.AddRange(chips);
        }
        var i = s.Selected == null ? -1 : s.Tabs.IndexOf(s.Selected);
        if (i >= 0 && i < tabRow.Children.Count)
        {
            var chip = tabRow.Children[i];
            Dispatcher.UIThread.Post(() => chip.BringIntoView(), DispatcherPriority.Background);
        }
    }

    public IReadOnlyList<Control> TabChips => tabRow.Children.ToList();

    Control TabChip(Tab t)
    {
        var selected = t == s.Selected;
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), Height = 36, MinWidth = 120, MaxWidth = 220 };
        string label; IBrush color;
        switch (t.Kind)
        {
            case TabKind.Request: label = t.Spec.Method.ToUpperInvariant(); color = Kit.MethodBrush(t.Spec.Method); break;
            case TabKind.Environment: label = "ENV"; color = Kit.Brush("Teal"); break;
            case TabKind.Globals: label = "GLB"; color = Kit.Brush("Teal"); break;
            case TabKind.Collection: label = "COL"; color = Kit.Brush("Purple"); break;
            case TabKind.Example: label = "EX"; color = Kit.StatusBrush(t.TargetId is Guid eid && s.Workspace.Example(eid) is { } x ? x.example.Status : null); break;
            case TabKind.Mock: label = "MOCK"; color = Kit.Brush("Teal"); break;
            default: label = "RUN"; color = Kit.Brush("Accent"); break;
        }
        var badge = new TextBlock { Text = label.Length > 6 ? label[..6] : label, FontSize = 10.5, FontWeight = FontWeight.Bold, Foreground = color, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12, 0, 6, 0) };
        g.Children.Add(badge);
        var title = Kit.Text((t.Unsaved ? "*" : "") + t.Title, 12.5, selected ? FontWeight.SemiBold : FontWeight.Normal);
        if (t.Unsaved) ToolTip.SetTip(title, "*" + t.Title + " (not saved)");
        Grid.SetColumn(title, 1);
        g.Children.Add(title);
        // The close box keeps its place; "*" before the name marks an unsaved request
        var close = new Button { Content = Kit.Icon(Icons.Close, 9), Width = 22, Height = 22, Padding = new Thickness(0), Margin = new Thickness(4, 0, 6, 0), HorizontalContentAlignment = HorizontalAlignment.Center };
        close.Classes.Add("ghost");
        ToolTip.SetTip(close, "Close (Ctrl+W)");
        close.Click += (_, e) => { e.Handled = true; _ = CloseTab(t); };
        var closeCell = new Grid();
        closeCell.Children.Add(close);
        double Rest() => selected ? 1 : 0;
        close.Opacity = Rest();
        Grid.SetColumn(closeCell, 2);
        g.Children.Add(closeCell);
        var chip = new Border { Child = g, Tag = t };
        chip.Classes.Add("tab");
        if (selected) chip.Classes.Add("selected");
        chip.PointerEntered += (_, _) => close.Opacity = 1;
        chip.PointerExited += (_, _) => close.Opacity = Rest();
        chip.PointerPressed += (_, e) =>
        {
            var p = e.GetCurrentPoint(chip).Properties;
            if (p.IsMiddleButtonPressed) { _ = CloseTab(t); e.Handled = true; }
            else if (p.IsLeftButtonPressed && !selected) s.Select(t);
        };
        ToolTip.SetTip(chip, t.Kind == TabKind.Request && t.Spec.Url.Length > 0 ? t.Spec.Url : t.Title);
        chip.ContextMenu = Kit.LazyMenu(() => new object[] {
                Item("Duplicate Tab", () => { var n = s.NewTab(t.Spec.Copy(), t.Name.Length > 0 ? t.Name + " Copy" : ""); n.Scripts = Json.Clone(t.Scripts); }),
                Item("Close Tab", () => _ = CloseTab(t)),
                Item("Close Other Tabs", () => s.CloseOthers(t)),
            });
        return chip;
    }

    async Task CloseTab(Tab t)
    {
        if (t.Dirty && t.NodeId != null)
        {
            var ok = await Dialogs.Confirm(this, "Close without saving?", $"\"{t.Title}\" has changes that aren't saved to its collection.", "Close", danger: false);
            if (!ok) return;
        }
        s.Close(t);
    }

    static MenuItem Shown(MenuItem m, bool show) { m.IsVisible = show; return m; }

    static MenuItem Item(string header, Action run)
    {
        var m = new MenuItem { Header = header };
        m.Click += (_, _) => run();
        return m;
    }

    // MARK: Body

    void RenderBody()
    {
        requestView = null;
        var t = s.Selected;
        if (t == null) { body.Content = null; return; }
        switch (t.Kind)
        {
            case TabKind.Request when t.Spec.IsGrpc:
                body.Content = Feature.IsOn(Feature.Grpc) ? new GrpcView(s, t, this) : FeatureUi.Off(Feature.Grpc, this);
                break;
            case TabKind.Request:
                requestView = new RequestView(s, t, this);
                body.Content = requestView;
                break;
            case TabKind.Environment when s.Workspace.Environments.FirstOrDefault(e => e.Id == t.TargetId) is { } env:
                body.Content = new EnvironmentView(s, env.Name, env.Values, n => s.Rename(env.Id, n));
                break;
            case TabKind.Globals:
                body.Content = new EnvironmentView(s, "Globals", s.Workspace.Globals, null);
                break;
            case TabKind.Collection when s.Workspace.Collections.FirstOrDefault(c => c.Id == t.TargetId) is { } c:
                body.Content = new CollectionView(s, c);
                break;
            case TabKind.Runner when s.Workspace.Collections.FirstOrDefault(c => c.Id == t.TargetId) is { } c:
                body.Content = Feature.IsOn(Feature.Runner) ? new RunnerView(s, c) : FeatureUi.Off(Feature.Runner, this);
                break;
            case TabKind.Example when t.TargetId is Guid eid && s.Workspace.Example(eid) != null:
                body.Content = Feature.IsOn(Feature.Examples) ? new ExampleView(s, this, eid) : FeatureUi.Off(Feature.Examples, this);
                break;
            case TabKind.Mock when s.Workspace.Collections.FirstOrDefault(c => c.Id == t.TargetId) is { } c:
                body.Content = Feature.IsOn(Feature.MockServer) ? new MockServerView(s, c) : FeatureUi.Off(Feature.MockServer, this);
                break;
            default:
                body.Content = Kit.Text("This item no longer exists.", 13, cls: "secondary");
                break;
        }
    }

    public RequestView? CurrentRequestView => requestView;

    // MARK: Sidebar

    void RenderSidebar()
    {
        var dock = new DockPanel();
        var header = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), Margin = new Thickness(14, 12, 8, 8) };
        header.Children.Add(Kit.Text(sidebarMode, 13.5, FontWeight.SemiBold));
        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        if (sidebarMode == "Collections") actions.Children.Add(Kit.Button(null, Icons.Plus, "ghost", "New collection", () => { var c = s.NewCollection(); expanded.Add(c.Id); RenderSidebar(); }));
        if (sidebarMode == "Environments") actions.Children.Add(Kit.Button(null, Icons.Plus, "ghost", "New environment", () => s.NewEnvironment()));
        if (sidebarMode == "History" && s.History.Count > 0)
            actions.Children.Add(Kit.Button("Clear", null, "ghost", "Clear history", async () => { if (await Dialogs.Confirm(this, "Clear history?", $"All {s.History.Count} items are removed.", "Clear")) s.ClearHistory(); }));
        Grid.SetColumn(actions, 1);
        header.Children.Add(actions);
        DockPanel.SetDock(header, Dock.Top);
        dock.Children.Add(header);

        var list = new StackPanel { Margin = new Thickness(6, 0, 6, 12), Spacing = 1 };
        switch (sidebarMode)
        {
            case "Collections": RenderCollections(list); break;
            case "Environments": RenderEnvironments(list); break;
            default: RenderHistory(list); break;
        }
        sidebarRows = list.Children.ToList();
        Control content = list;
        if (list.Children.Count > SidebarVirtualizeAbove)
        {
            // A big tree: only the rows on screen are laid out
            var rows = list.Children.ToList();
            list.Children.Clear();
            content = new ItemsControl
            {
                ItemsSource = rows, Margin = list.Margin,
                ItemsPanel = new Avalonia.Controls.Templates.FuncTemplate<Panel?>(() => new VirtualizingStackPanel { Margin = new Thickness(0) }),
            };
        }
        dock.Children.Add(new ScrollViewer { Content = content, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled });
        sidebarHost.Child = dock;
    }

    /// A sidebar row whose highlight follows the selected tab (see UpdateSidebarSelection).
    static Button Row(Control content, Func<bool> isSelected, Action click, double indent = 0)
    {
        var b = Row(content, isSelected(), click, indent);
        b.Tag = isSelected;
        return b;
    }

    /// Sidebars longer than this lay out only the rows on screen.
    const int SidebarVirtualizeAbove = 150;
    /// Every row of the sidebar as last built (also the ones a virtualized list hasn't shown yet).
    List<Control> sidebarRows = new();

    /// Re-highlights the sidebar rows for the selected tab without rebuilding them.
    void UpdateSidebarSelection()
    {
        foreach (var c in sidebarRows)
            if (c is Button { Tag: Func<bool> isSelected } b) b.Classes.Set("selected", isSelected());
    }

    static Button Row(Control content, bool selected, Action click, double indent = 0)
    {
        var b = new Button { Content = content, Padding = new Thickness(6 + indent, 5, 6, 5) };
        b.Classes.Add("row");
        if (selected) b.Classes.Add("selected");
        b.Click += (_, _) => click();
        return b;
    }

    static TextBlock Hint(string text) =>
        new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(8, 4), FontSize = 12.5 }.Res(TextBlock.ForegroundProperty, "TextSecondary");

    static TextBlock MethodLabel(string method)
    {
        var m = method.ToUpperInvariant();
        return new TextBlock { Text = m.Length > 6 ? m[..6] : m, FontSize = 10.5, FontWeight = FontWeight.Bold, Foreground = Kit.MethodBrush(m), VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 0, 8, 0) };
    }

    void RenderCollections(StackPanel list)
    {
        if (s.Workspace.Collections.Count == 0)
        {
            list.Children.Add(Hint("Create a collection to save requests, or import one from Postman."));
            var imp = Kit.Button("Import", Icons.Import, click: () => _ = Import());
            imp.Margin = new Thickness(8, 6);
            list.Children.Add(imp);
            return;
        }
        foreach (var c in s.Workspace.Collections)
        {
            var open = expanded.Contains(c.Id);
            var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            content.Children.Add(Kit.Icon(open ? Icons.ChevronDown : Icons.ChevronRight, 12));
            content.Children.Add(Kit.Text(c.Name, 13, FontWeight.SemiBold));
            var row = Row(content, () => s.Selected?.Kind == TabKind.Collection && s.Selected.TargetId == c.Id, () =>
            {
                if (!expanded.Remove(c.Id)) expanded.Add(c.Id);
                RenderSidebar();
            });
            row.DoubleTapped += (_, _) => s.OpenSpecial(TabKind.Collection, c.Id, c.Name);
            row.ContextMenu = Kit.LazyMenu(() => new object[] {
                    Item("Open", () => s.OpenSpecial(TabKind.Collection, c.Id, c.Name)),
                    Item("New Request", () => { expanded.Add(c.Id); s.NewRequest(c, null); }),
                    Shown(Item("New gRPC Request", () => { expanded.Add(c.Id); s.NewGrpcRequest(c, null); }), Feature.IsOn(Feature.Grpc)),
                    Item("New Folder", () => { expanded.Add(c.Id); s.NewFolder(c, null); }),
                    Shown(Item("Run Collection", () => s.OpenSpecial(TabKind.Runner, c.Id, "Run · " + c.Name)), Feature.IsOn(Feature.Runner)),
                    Shown(Item(s.MockSessions.TryGetValue(c.Id, out var mock) && mock.Running ? "Mock Server (running)…" : "Start Mock Server", () => s.StartMockServer(c.Id)), Feature.IsOn(Feature.MockServer)),
                    Shown(Item("Export Documentation (HTML)…", async () => { if (await DocsUi.Export(this, s, c)) ShowToast("Documentation exported"); }), Feature.IsOn(Feature.Docs)),
                    new Separator(),
                    Item("Rename", async () => { if (await Dialogs.Ask(this, "Rename", "Collection name", c.Name, "Rename") is { } n) s.Rename(c.Id, n); }),
                    Item("Duplicate", () => s.Duplicate(c.Id)),
                    Item("Export…", async () => { if (await Dialogs.SaveText(this, "Export collection", c.Name + ".postman_collection.json", Postman.ExportCollection(c))) ShowToast("Exported"); }),
                    Shown(Item("Export with Password…", () => _ = ExportLocked("collection", c.Name + ".postman_collection.json", Postman.ExportCollection(c))), s.Settings.PasswordExport),
                    new Separator(),
                    Item("Delete", async () => { if (await Dialogs.Confirm(this, $"Delete \"{c.Name}\"?", "The collection is moved to the Trash folder in Postix's data.")) s.Delete(c.Id); }),
                });
            list.Children.Add(row);
            if (open)
            {
                RenderNodes(list, c, c.Items, 1);
                if (c.Items.Count == 0)
                    list.Children.Add(new TextBlock { Text = "This collection is empty", FontSize = 12, Margin = new Thickness(36, 2, 0, 4) }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
            }
        }
    }

    void RenderNodes(StackPanel list, RequestCollection c, List<Node> items, int depth)
    {
        foreach (var n in items)
        {
            var indent = depth * 16;
            if (n.IsFolder)
            {
                var open = expanded.Contains(n.Id);
                var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                content.Children.Add(Kit.Icon(open ? Icons.ChevronDown : Icons.ChevronRight, 12));
                content.Children.Add(Kit.Icon(Icons.Folder, 13));
                content.Children.Add(Kit.Text(n.Name, 13));
                var row = Row(content, false, () => { if (!expanded.Remove(n.Id)) expanded.Add(n.Id); RenderSidebar(); }, indent);
                row.ContextMenu = Kit.LazyMenu(() => new object[] {
                        Item("New Request", () => { expanded.Add(n.Id); s.NewRequest(c, n); }),
                        Shown(Item("New gRPC Request", () => { expanded.Add(n.Id); s.NewGrpcRequest(c, n); }), Feature.IsOn(Feature.Grpc)),
                        Item("New Folder", () => { expanded.Add(n.Id); s.NewFolder(c, n); }),
                        Shown(Item("Description…", () => _ = DocsUi.EditFolderDescription(this, s, n)), Feature.IsOn(Feature.Docs)),
                        Item("Rename", async () => { if (await Dialogs.Ask(this, "Rename", "Folder name", n.Name, "Rename") is { } x) s.Rename(n.Id, x); }),
                        Item("Duplicate", () => s.Duplicate(n.Id)),
                        Item("Delete", async () => { if (await Dialogs.Confirm(this, $"Delete \"{n.Name}\"?", "The folder and its requests are deleted.")) s.Delete(n.Id); }),
                    });
                list.Children.Add(row);
                if (open) RenderNodes(list, c, n.Items, depth + 1);
            }
            else
            {
                var hasExamples = n.Examples is { Count: > 0 } && Feature.IsOn(Feature.Examples);
                var exOpen = hasExamples && expanded.Contains(n.Id);
                var content = new Grid { ColumnDefinitions = new ColumnDefinitions("46,*,Auto") };
                content.Children.Add(MethodLabel(n.Spec?.Method ?? "GET"));
                var name = Kit.Text(n.Name, 13); Grid.SetColumn(name, 1); content.Children.Add(name);
                if (hasExamples)
                {
                    // Examples fold out under the request: a small count with a chevron at the row's end
                    var tog = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, Background = Brushes.Transparent, Cursor = new Cursor(StandardCursorType.Hand), VerticalAlignment = VerticalAlignment.Center };
                    tog.Children.Add(new TextBlock { Text = n.Examples!.Count.ToString(), FontSize = 10.5, VerticalAlignment = VerticalAlignment.Center }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
                    var chev = Kit.Icon(exOpen ? Icons.ChevronDown : Icons.ChevronRight, 11); chev.Res(PathIcon.ForegroundProperty, "TextTertiary");
                    tog.Children.Add(chev);
                    ToolTip.SetTip(tog, $"{n.Examples.Count} example{(n.Examples.Count == 1 ? "" : "s")}: {(exOpen ? "hide" : "show")}");
                    tog.PointerPressed += (_, e) => { if (!expanded.Remove(n.Id)) expanded.Add(n.Id); RenderSidebar(); e.Handled = true; };
                    Grid.SetColumn(tog, 2); content.Children.Add(tog);
                }
                var row = Row(content, () => s.Selected?.NodeId == n.Id, () => s.OpenRequest(c, n), Math.Max(0, indent - 18));
                row.ContextMenu = Kit.LazyMenu(() => new object[] {
                        Item("Open", () => s.OpenRequest(c, n)),
                        Item("Rename", async () => { if (await Dialogs.Ask(this, "Rename", "Request name", n.Name, "Rename") is { } x) s.Rename(n.Id, x); }),
                        Item("Duplicate", () => s.Duplicate(n.Id)),
                        Item("Copy as curl", async () => { if (Clipboard is { } cb) { await cb.SetTextAsync(Curl.Export(n.Spec ?? new())); ShowToast("Copied as curl"); } }),
                        Item("Delete", async () => { if (await Dialogs.Confirm(this, $"Delete \"{n.Name}\"?", "The request is deleted from the collection.")) s.Delete(n.Id); }),
                    });
                list.Children.Add(row);
                if (exOpen) foreach (var e in n.Examples!) list.Children.Add(ExampleRow(e, indent));
            }
        }
    }

    void RenderEnvironments(StackPanel list)
    {
        var globals = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        globals.Children.Add(Kit.Icon(Icons.Environments, 13));
        globals.Children.Add(Kit.Text("Globals", 13));
        list.Children.Add(Row(globals, () => s.Selected?.Kind == TabKind.Globals, () => s.OpenSpecial(TabKind.Globals, null, "Globals")));
        list.Children.Add(new Border { Height = 1, Margin = new Thickness(6, 6) }.Res(Border.BackgroundProperty, "Border"));
        if (s.Workspace.Environments.Count == 0)
            list.Children.Add(Hint("An environment is a set of variables, like {{base}} or {{token}}, that you can switch at the top right."));
        foreach (var e in s.Workspace.Environments)
        {
            var active = e.Id == s.Workspace.ActiveEnvironmentId;
            var g = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
            g.Children.Add(Kit.Text(e.Name, 13, active ? FontWeight.SemiBold : FontWeight.Normal));
            if (active) { var p = Kit.Pill("Active", Kit.Brush("Green"), 10.5); Grid.SetColumn(p, 1); g.Children.Add(p); }
            var row = Row(g, () => s.Selected?.Kind == TabKind.Environment && s.Selected.TargetId == e.Id, () => s.OpenSpecial(TabKind.Environment, e.Id, e.Name));
            row.ContextMenu = Kit.LazyMenu(() => new object[] {
                    Item(active ? "Deactivate" : "Set Active", () => s.SetActiveEnvironment(active ? null : e.Id)),
                    Item("Rename", async () => { if (await Dialogs.Ask(this, "Rename", "Environment name", e.Name, "Rename") is { } x) s.Rename(e.Id, x); }),
                    Item("Duplicate", () => s.Duplicate(e.Id)),
                    Item("Export…", async () => { if (await Dialogs.SaveText(this, "Export environment", e.Name + ".postman_environment.json", Postman.ExportEnvironment(e))) ShowToast("Exported (secret values included)"); }),
                    Shown(Item("Export with Password…", () => _ = ExportLocked("environment, secret values included,", e.Name + ".postman_environment.json", Postman.ExportEnvironment(e))), s.Settings.PasswordExport),
                    Item("Delete", async () => { if (await Dialogs.Confirm(this, $"Delete \"{e.Name}\"?", "The environment is moved to the Trash folder in Postix's data, and its secret values are removed.")) s.Delete(e.Id); }),
                });
            list.Children.Add(row);
        }
    }

    void RenderHistory(StackPanel list)
    {
        if (s.History.Count == 0) { list.Children.Add(Hint("Requests you send appear here.")); return; }
        string? day = null;
        foreach (var h in s.History.Take(300))
        {
            var date = h.Execution.Date.Date;
            var d = date == DateTime.Today ? "Today" : date == DateTime.Today.AddDays(-1) ? "Yesterday" : h.Execution.Date.ToString("d MMMM yyyy", System.Globalization.CultureInfo.InvariantCulture);
            if (d != day)
            {
                day = d;
                list.Children.Add(new TextBlock { Text = d, FontSize = 11.5, FontWeight = FontWeight.SemiBold, Margin = new Thickness(8, 10, 0, 4) }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
            }
            var g = new Grid { ColumnDefinitions = new ColumnDefinitions("46,*,Auto") };
            g.Children.Add(MethodLabel(h.Execution.Sent?.Method ?? h.Spec.Method));
            var url = Kit.Text(h.Execution.Sent?.Url ?? h.Spec.Url, 12.5); Grid.SetColumn(url, 1); g.Children.Add(url);
            var status = new TextBlock { Text = h.Execution.Response?.Status.ToString() ?? "ERR", FontSize = 11, FontWeight = FontWeight.SemiBold, Foreground = Kit.StatusBrush(h.Execution.Response?.Status), Margin = new Thickness(6, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(status, 2); g.Children.Add(status);
            var row = Row(g, false, () => s.OpenHistory(h));
            ToolTip.SetTip(row, $"{h.Execution.Date:HH:mm:ss} · {h.Name}");
            list.Children.Add(row);
        }
    }
}
