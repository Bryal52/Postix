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
public sealed class MainWindow : Window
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
        var plus = Kit.Button(null, Icons.Plus, "ghost", "New tab (Ctrl+T)", () => s.NewTab());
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
        bodyLayer.Children.Add(Bug);
        toast.Res(Border.BackgroundProperty, "Text");
        toast.Child = new TextBlock { FontSize = 12.5, TextWrapping = TextWrapping.Wrap, MaxWidth = 560 }.Res(TextBlock.ForegroundProperty, "Page");
        bodyLayer.Children.Add(toast);
        Grid.SetRow(bodyLayer, 2);
        main.Children.Add(bodyLayer);
        Grid.SetColumn(main, 3);
        root.Children.Add(main);
        Content = root;

        s.WorkspaceChanged += () => { RenderSidebar(); RefreshEnvPicker(); };
        s.TabsChanged += () => { RenderTabs(); RenderBody(); RenderSidebar(); };
        s.HistoryChanged += () => { if (sidebarMode == "History") RenderSidebar(); };
        s.TabUpdated += t => { if (t == s.Selected) requestView?.Refresh(); RenderTabs(); };
        s.Toast += ShowToast;
        ActualThemeVariantChanged += (_, _) => { RenderSidebar(); RenderTabs(); RenderBody(); };
        Closing += (_, _) => { s.Settings.Width = Width; s.Settings.Height = Height; s.SaveNow(); };

        KeyBindings.Add(new KeyBinding { Gesture = new KeyGesture(Key.Enter, KeyModifiers.Control), Command = new Cmd(() => { if (s.Selected?.Kind == TabKind.Request) _ = s.Send(s.Selected); }) });
        KeyBindings.Add(new KeyBinding { Gesture = new KeyGesture(Key.S, KeyModifiers.Control), Command = new Cmd(() => _ = SaveSelected()) });
        KeyBindings.Add(new KeyBinding { Gesture = new KeyGesture(Key.T, KeyModifiers.Control), Command = new Cmd(() => s.NewTab()) });
        KeyBindings.Add(new KeyBinding { Gesture = new KeyGesture(Key.W, KeyModifiers.Control), Command = new Cmd(() => { if (s.Selected != null) _ = CloseTab(s.Selected); }) });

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
        var import = Kit.Button(null, Icons.Import, "rail", "Import a Postman collection, environment or curl", () => _ = Import());
        var theme = Kit.Button(null, Icons.Theme, "rail", ThemeTip());
        theme.Click += (_, _) =>
        {
            s.Settings.Theme = s.Settings.Theme switch { "System" => "Light", "Light" => "Dark", _ => "System" };
            App.ApplyTheme(s.Settings.Theme);
            ToolTip.SetTip(theme, ThemeTip());
            s.TabsEdited();
        };
        bottom.Children.Add(import);
        bottom.Children.Add(theme);
        DockPanel.SetDock(bottom, Dock.Bottom);
        panel.Children.Add(bottom);
        return panel;
    }

    string ThemeTip() => $"Theme: {s.Settings.Theme} (click to switch)";

    async Task Import()
    {
        var text = await Dialogs.OpenText(this, "Import");
        if (text == null) return;
        try { ShowToast(s.Import(text)); }
        catch (Exception e) { ShowToast("Could not import: " + e.Message); }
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

    void RenderTabs()
    {
        tabRow.Children.Clear();
        foreach (var t in s.Tabs) tabRow.Children.Add(TabChip(t));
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
            default: label = "RUN"; color = Kit.Brush("Accent"); break;
        }
        var badge = new TextBlock { Text = label.Length > 6 ? label[..6] : label, FontSize = 10.5, FontWeight = FontWeight.Bold, Foreground = color, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12, 0, 6, 0) };
        g.Children.Add(badge);
        var title = Kit.Text(t.Title, 12.5, selected ? FontWeight.SemiBold : FontWeight.Normal);
        Grid.SetColumn(title, 1);
        g.Children.Add(title);
        // The close box keeps its place; a dot shows unsaved changes until the pointer is over the tab
        var close = new Button { Content = Kit.Icon(Icons.Close, 9), Width = 22, Height = 22, Padding = new Thickness(0), Margin = new Thickness(4, 0, 6, 0), HorizontalContentAlignment = HorizontalAlignment.Center };
        close.Classes.Add("ghost");
        ToolTip.SetTip(close, "Close (Ctrl+W)");
        close.Click += (_, e) => { e.Handled = true; _ = CloseTab(t); };
        var dot = new Border { Width = 7, Height = 7, CornerRadius = new CornerRadius(4), IsHitTestVisible = false, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, IsVisible = t.Dirty }.Res(Border.BackgroundProperty, "Accent");
        var closeCell = new Grid();
        closeCell.Children.Add(close);
        closeCell.Children.Add(dot);
        double Rest() => t.Dirty ? 0 : (selected ? 1 : 0);
        close.Opacity = Rest();
        Grid.SetColumn(closeCell, 2);
        g.Children.Add(closeCell);
        var chip = new Border { Child = g, Tag = t };
        chip.Classes.Add("tab");
        if (selected) chip.Classes.Add("selected");
        chip.PointerEntered += (_, _) => { close.Opacity = 1; dot.IsVisible = false; };
        chip.PointerExited += (_, _) => { close.Opacity = Rest(); dot.IsVisible = t.Dirty; };
        chip.PointerPressed += (_, e) =>
        {
            var p = e.GetCurrentPoint(chip).Properties;
            if (p.IsMiddleButtonPressed) { _ = CloseTab(t); e.Handled = true; }
            else if (p.IsLeftButtonPressed && !selected) s.Select(t);
        };
        ToolTip.SetTip(chip, t.Kind == TabKind.Request && t.Spec.Url.Length > 0 ? t.Spec.Url : t.Title);
        chip.ContextMenu = new ContextMenu
        {
            ItemsSource = new object[]
            {
                Item("Duplicate Tab", () => { var n = s.NewTab(t.Spec.Copy(), t.Name.Length > 0 ? t.Name + " Copy" : ""); n.Scripts = Json.Clone(t.Scripts); }),
                Item("Close Tab", () => _ = CloseTab(t)),
                Item("Close Other Tabs", () => s.CloseOthers(t)),
            },
        };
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
                body.Content = new RunnerView(s, c);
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
        dock.Children.Add(new ScrollViewer { Content = list, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled });
        sidebarHost.Child = dock;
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
            var row = Row(content, s.Selected?.Kind == TabKind.Collection && s.Selected.TargetId == c.Id, () =>
            {
                if (!expanded.Remove(c.Id)) expanded.Add(c.Id);
                RenderSidebar();
            });
            row.DoubleTapped += (_, _) => s.OpenSpecial(TabKind.Collection, c.Id, c.Name);
            row.ContextMenu = new ContextMenu
            {
                ItemsSource = new object[]
                {
                    Item("Open", () => s.OpenSpecial(TabKind.Collection, c.Id, c.Name)),
                    Item("New Request", () => { expanded.Add(c.Id); s.NewRequest(c, null); }),
                    Item("New Folder", () => { expanded.Add(c.Id); s.NewFolder(c, null); }),
                    Item("Run Collection", () => s.OpenSpecial(TabKind.Runner, c.Id, "Run · " + c.Name)),
                    new Separator(),
                    Item("Rename", async () => { if (await Dialogs.Ask(this, "Rename", "Collection name", c.Name, "Rename") is { } n) s.Rename(c.Id, n); }),
                    Item("Duplicate", () => s.Duplicate(c.Id)),
                    Item("Export…", async () => { if (await Dialogs.SaveText(this, "Export collection", c.Name + ".postman_collection.json", Postman.ExportCollection(c))) ShowToast("Exported"); }),
                    new Separator(),
                    Item("Delete", async () => { if (await Dialogs.Confirm(this, $"Delete \"{c.Name}\"?", "The collection is moved to the Trash folder in Postix's data.")) s.Delete(c.Id); }),
                },
            };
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
                row.ContextMenu = new ContextMenu
                {
                    ItemsSource = new object[]
                    {
                        Item("New Request", () => { expanded.Add(n.Id); s.NewRequest(c, n); }),
                        Item("New Folder", () => { expanded.Add(n.Id); s.NewFolder(c, n); }),
                        Item("Rename", async () => { if (await Dialogs.Ask(this, "Rename", "Folder name", n.Name, "Rename") is { } x) s.Rename(n.Id, x); }),
                        Item("Duplicate", () => s.Duplicate(n.Id)),
                        Item("Delete", async () => { if (await Dialogs.Confirm(this, $"Delete \"{n.Name}\"?", "The folder and its requests are deleted.")) s.Delete(n.Id); }),
                    },
                };
                list.Children.Add(row);
                if (open) RenderNodes(list, c, n.Items, depth + 1);
            }
            else
            {
                var content = new Grid { ColumnDefinitions = new ColumnDefinitions("46,*") };
                content.Children.Add(MethodLabel(n.Spec?.Method ?? "GET"));
                var name = Kit.Text(n.Name, 13); Grid.SetColumn(name, 1); content.Children.Add(name);
                var row = Row(content, s.Selected?.NodeId == n.Id, () => s.OpenRequest(c, n), Math.Max(0, indent - 18));
                row.ContextMenu = new ContextMenu
                {
                    ItemsSource = new object[]
                    {
                        Item("Open", () => s.OpenRequest(c, n)),
                        Item("Rename", async () => { if (await Dialogs.Ask(this, "Rename", "Request name", n.Name, "Rename") is { } x) s.Rename(n.Id, x); }),
                        Item("Duplicate", () => s.Duplicate(n.Id)),
                        Item("Copy as curl", async () => { if (Clipboard is { } cb) { await cb.SetTextAsync(Curl.Export(n.Spec ?? new())); ShowToast("Copied as curl"); } }),
                        Item("Delete", async () => { if (await Dialogs.Confirm(this, $"Delete \"{n.Name}\"?", "The request is deleted from the collection.")) s.Delete(n.Id); }),
                    },
                };
                list.Children.Add(row);
            }
        }
    }

    void RenderEnvironments(StackPanel list)
    {
        var globals = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        globals.Children.Add(Kit.Icon(Icons.Environments, 13));
        globals.Children.Add(Kit.Text("Globals", 13));
        list.Children.Add(Row(globals, s.Selected?.Kind == TabKind.Globals, () => s.OpenSpecial(TabKind.Globals, null, "Globals")));
        list.Children.Add(new Border { Height = 1, Margin = new Thickness(6, 6) }.Res(Border.BackgroundProperty, "Border"));
        if (s.Workspace.Environments.Count == 0)
            list.Children.Add(Hint("An environment is a set of variables, like {{base}} or {{token}}, that you can switch at the top right."));
        foreach (var e in s.Workspace.Environments)
        {
            var active = e.Id == s.Workspace.ActiveEnvironmentId;
            var g = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
            g.Children.Add(Kit.Text(e.Name, 13, active ? FontWeight.SemiBold : FontWeight.Normal));
            if (active) { var p = Kit.Pill("Active", Kit.Brush("Green"), 10.5); Grid.SetColumn(p, 1); g.Children.Add(p); }
            var row = Row(g, s.Selected?.Kind == TabKind.Environment && s.Selected.TargetId == e.Id, () => s.OpenSpecial(TabKind.Environment, e.Id, e.Name));
            row.ContextMenu = new ContextMenu
            {
                ItemsSource = new object[]
                {
                    Item(active ? "Deactivate" : "Set Active", () => s.SetActiveEnvironment(active ? null : e.Id)),
                    Item("Rename", async () => { if (await Dialogs.Ask(this, "Rename", "Environment name", e.Name, "Rename") is { } x) s.Rename(e.Id, x); }),
                    Item("Duplicate", () => s.Duplicate(e.Id)),
                    Item("Export…", async () => { if (await Dialogs.SaveText(this, "Export environment", e.Name + ".postman_environment.json", Postman.ExportEnvironment(e))) ShowToast("Exported (secret values included)"); }),
                    Item("Delete", async () => { if (await Dialogs.Confirm(this, $"Delete \"{e.Name}\"?", "The environment is moved to the Trash folder in Postix's data, and its secret values are removed.")) s.Delete(e.Id); }),
                },
            };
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
