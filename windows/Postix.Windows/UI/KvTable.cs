using Avalonia;
using Avalonia.Collections;
using Avalonia.Controls;
using Avalonia.Controls.Templates;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Postix.Core;

namespace Postix.UI;

/// Key | Value table with on/off boxes; typing into the last (empty) row adds a row, as in Postman.
public sealed class KvTable : Border
{
    readonly List<KV> rows;
    readonly Action changed;
    readonly bool files;
    readonly StackPanel list = new();
    public const double KeyWidth = 240;
    /// Tables longer than this create only the rows on screen.
    public const int VirtualizeAbove = 60;
    /// One row of the table: null until the "Add new" row gets typed into.
    sealed class Slot { public KV? Kv; }
    /// Big tables: the rows as items of a virtualized list (null for small tables, whose rows live in `list`).
    readonly AvaloniaList<Slot>? items;

    public KvTable(List<KV> rows, Action changed, bool files = false, string keyHint = "Key", string valueHint = "Value")
    {
        this.rows = rows; this.changed = changed; this.files = files;
        BorderThickness = new Thickness(1);
        CornerRadius = new CornerRadius(8);
        ClipToBounds = true;
        this.Res(BorderBrushProperty, "Border").Res(BackgroundProperty, "Surface");
        var header = RowGrid();
        header.Res(Panel.BackgroundProperty, "SurfaceAlt");
        header.Children.Add(Cell(Kit.Text(keyHint, 11.5, FontWeight.SemiBold, "secondary"), 1));
        header.Children.Add(Cell(Kit.Text(valueHint, 11.5, FontWeight.SemiBold, "secondary"), 2));
        list.Children.Add(header);
        if (rows.Count > VirtualizeAbove)
        {
            items = new AvaloniaList<Slot>(rows.Select(r => new Slot { Kv = r })) { new Slot() };
            list.Children.Add(new ItemsControl
            {
                ItemsSource = items,
                ItemsPanel = new FuncTemplate<Panel?>(() => new VirtualizingStackPanel()),
                ItemTemplate = new FuncDataTemplate<Slot>((slot, _) => Row(slot), supportsRecycling: false),
            });
        }
        else
        {
            foreach (var kv in rows) list.Children.Add(Row(new Slot { Kv = kv }));
            list.Children.Add(Row(new Slot()));
        }
        Child = list;
    }

    Grid RowGrid()
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions($"34,{KeyWidth},*,{(files ? "86," : "")}30"), MinHeight = 30 };
        return g;
    }

    static Control Cell(Control c, int col) { Grid.SetColumn(c, col); c.Margin = new Thickness(8, 0); return c; }

    /// The empty "Add new" row at the end.
    void AddEmptyRow()
    {
        if (items != null) items.Add(new Slot());
        else list.Children.Add(Row(new Slot()));
    }

    Control Row(Slot slot)
    {
        var kv = slot.Kv;
        var border = new Border { BorderThickness = new Thickness(0, 1, 0, 0) }.Res(Border.BorderBrushProperty, "Border");
        var g = RowGrid();
        var check = new CheckBox { IsChecked = kv?.Enabled ?? true, IsVisible = kv != null, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(6, 0, 0, 0) };
        var key = new TextBox { Text = kv?.Key ?? "", Watermark = kv == null ? "Add new" : "" };
        var value = new TextBox { Text = kv?.Value ?? "" };
        key.Classes.Add("cell"); value.Classes.Add("cell");
        VariableHover.Attach(value); VariableHover.Attach(key);
        Grid.SetColumn(check, 0); Grid.SetColumn(key, 1); Grid.SetColumn(value, 2);
        g.Children.Add(check); g.Children.Add(key); g.Children.Add(value);
        var del = new Button { Content = Kit.Icon(Icons.Close, 10), IsVisible = kv != null, VerticalAlignment = VerticalAlignment.Center };
        del.Classes.Add("ghost");
        ToolTip.SetTip(del, "Delete row");
        Grid.SetColumn(del, files ? 4 : 3);
        g.Children.Add(del);

        ComboBox? kind = null;
        Button? choose = null;
        if (files)
        {
            kind = new ComboBox { ItemsSource = new[] { "Text", "File" }, SelectedIndex = kv?.IsFile == true ? 1 : 0, MinHeight = 26, Margin = new Thickness(2), FontSize = 12, IsVisible = kv != null };
            Grid.SetColumn(kind, 3);
            g.Children.Add(kind);
            choose = new Button { Content = "Choose…", IsVisible = kv?.IsFile == true, HorizontalAlignment = HorizontalAlignment.Right, Padding = new Thickness(8, 2), Margin = new Thickness(0, 2, 4, 2), FontSize = 12 };
            Grid.SetColumn(choose, 2);
            g.Children.Add(choose);
            value.Watermark = kv?.IsFile == true ? "Path to a file (read on Send)" : "";
        }

        border.Child = g;
        KV? row = kv;
        void Ensure()
        {
            if (row != null) return;
            row = new KV();
            rows.Add(row);
            slot.Kv = row;
            check.IsVisible = true; del.IsVisible = true; key.Watermark = "";
            if (kind != null) kind.IsVisible = true;
            AddEmptyRow();
        }
        // TextBoxes also report their text when they are first shown: only real edits count (each change rebuilds the URL and more)
        key.TextChanged += (_, _) => { if (row == null ? string.IsNullOrEmpty(key.Text) : row.Key == (key.Text ?? "")) return; Ensure(); row!.Key = key.Text ?? ""; changed(); };
        value.TextChanged += (_, _) => { if (row == null ? string.IsNullOrEmpty(value.Text) : row.Value == (value.Text ?? "")) return; Ensure(); row!.Value = value.Text ?? ""; changed(); };
        check.IsCheckedChanged += (_, _) => { if (row == null || row.Enabled == (check.IsChecked == true)) return; row.Enabled = check.IsChecked == true; changed(); };
        del.Click += (_, _) =>
        {
            if (row == null) return;
            rows.Remove(row);
            if (items != null) items.Remove(slot); else list.Children.Remove(border);
            changed();
        };
        if (kind != null)
            kind.SelectionChanged += (_, _) =>
            {
                if (row == null) return;
                row.IsFile = kind.SelectedIndex == 1;
                choose!.IsVisible = row.IsFile;
                value.Watermark = row.IsFile ? "Path to a file (read on Send)" : "";
                changed();
            };
        if (choose != null)
            choose.Click += async (_, _) =>
            {
                var top = TopLevel.GetTopLevel(this);
                if (top == null) return;
                var picked = await top.StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions { AllowMultiple = false, Title = "File to upload" });
                if (picked.FirstOrDefault()?.TryGetLocalPath() is { } path) value.Text = path;
            };
        return border;
    }
}

/// Small modal windows: a name, a question, a choice of place.
public static class Dialogs
{
    static Window Frame(string title, Control content, double width = 380)
    {
        var w = new Window
        {
            Title = title, Width = width, SizeToContent = SizeToContent.Height, CanResize = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, ShowInTaskbar = false,
            Content = new Border { Padding = new Thickness(18), Child = content },
        };
        return w;
    }

    /// Replaces the text prompt in the UI check (title, initial text → answer).
    public static Func<string, string, string?>? AskAnswer;

    public static async Task<string?> Ask(Window owner, string title, string label, string initial = "", string ok = "OK")
    {
        if (AskAnswer != null) return AskAnswer(title, initial);
        var box = new TextBox { Text = initial };
        string? result = null;
        Window? w = null;
        var okB = Kit.Button(ok, cls: "primary", click: () => { result = box.Text; w!.Close(); });
        okB.IsDefault = true;
        var cancel = Kit.Button("Cancel", click: () => w!.Close());
        cancel.IsCancel = true;
        var panel = new StackPanel { Spacing = 10 };
        panel.Children.Add(Kit.Text(label, 13, FontWeight.SemiBold));
        panel.Children.Add(box);
        panel.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right, Children = { cancel, okB } });
        w = Frame(title, panel);
        w.Opened += (_, _) => { box.Focus(); box.SelectAll(); };
        await w.ShowDialog(owner);
        return result;
    }

    public static async Task<bool> Confirm(Window owner, string title, string message, string ok = "Delete", bool danger = true)
    {
        bool result = false;
        Window? w = null;
        var okB = Kit.Button(ok, cls: danger ? "primary danger" : "primary", click: () => { result = true; w!.Close(); });
        var cancel = Kit.Button("Cancel", click: () => w!.Close());
        cancel.IsCancel = true; cancel.IsDefault = true;
        var panel = new StackPanel { Spacing = 12 };
        panel.Children.Add(Kit.Text(title, 14, FontWeight.SemiBold));
        panel.Children.Add(new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        panel.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right, Children = { cancel, okB } });
        w = Frame(title, panel, 420);
        await w.ShowDialog(owner);
        return result;
    }

    /// Save As: a name and a collection (or one of its folders).
    public static async Task<(string name, RequestCollection c, Node? folder)?> SaveAs(Window owner, Workspace ws, string name)
    {
        var places = new List<(string label, RequestCollection c, Node? f)>();
        foreach (var c in ws.Collections)
        {
            places.Add((c.Name, c, null));
            void Walk(List<Node> items, string prefix)
            {
                foreach (var n in items.Where(n => n.IsFolder)) { places.Add((prefix + n.Name, c, n)); Walk(n.Items, prefix + n.Name + " / "); }
            }
            Walk(c.Items, c.Name + " / ");
        }
        var box = new TextBox { Text = name };
        var pick = new ComboBox { ItemsSource = places.Select(p => p.label).Append("+ New collection").ToList(), SelectedIndex = 0, HorizontalAlignment = HorizontalAlignment.Stretch };
        (string, RequestCollection, Node?)? result = null;
        Window? w = null;
        var okB = Kit.Button("Save", cls: "primary", click: () =>
        {
            var i = pick.SelectedIndex;
            var n = (box.Text ?? "").Trim();
            if (n.Length == 0) return;
            if (i < 0 || i >= places.Count)
            {
                var c = new RequestCollection { Name = "New Collection" };
                ws.Collections.Add(c);
                result = (n, c, null);
            }
            else result = (n, places[i].c, places[i].f);
            w!.Close();
        });
        okB.IsDefault = true;
        var cancel = Kit.Button("Cancel", click: () => w!.Close());
        cancel.IsCancel = true;
        var panel = new StackPanel { Spacing = 10 };
        panel.Children.Add(Kit.Text("Request name", 12.5, FontWeight.SemiBold));
        panel.Children.Add(box);
        panel.Children.Add(Kit.Text("Save to", 12.5, FontWeight.SemiBold));
        panel.Children.Add(pick);
        panel.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 6, 0, 0), Children = { cancel, okB } });
        w = Frame("Save Request", panel, 420);
        w.Opened += (_, _) => { box.Focus(); box.SelectAll(); };
        await w.ShowDialog(owner);
        return result;
    }

    /// "Add variable" / "Set as variable": name, value and where to save it. Replaced in the UI check.
    public static Func<Window, string, string, string, List<AppState.VariableTarget>, Task<(string name, string value, AppState.VariableTarget target)?>> AskVariable = AskVariableDialog;

    static async Task<(string, string, AppState.VariableTarget)?> AskVariableDialog(Window owner, string title, string name, string value, List<AppState.VariableTarget> targets)
    {
        var nameBox = new TextBox { Text = name, Watermark = "token" };
        var valueBox = new TextBox { Text = value, Watermark = "Value" };
        var where = new ComboBox { ItemsSource = targets.Select(t => t.Title).ToList(), SelectedIndex = 0, HorizontalAlignment = HorizontalAlignment.Stretch };
        var error = new TextBlock { FontSize = 12, IsVisible = false, Text = "Enter a name without { }, for example token or cardId" }.Res(TextBlock.ForegroundProperty, "Red");
        (string, string, AppState.VariableTarget)? result = null;
        Window? w = null;
        var okB = Kit.Button("Save", cls: "primary", click: () =>
        {
            if (VariableHint.ValidName(nameBox.Text) is not { } n) { error.IsVisible = true; return; }
            result = (n, valueBox.Text ?? "", targets[Math.Max(0, where.SelectedIndex)]);
            w!.Close();
        });
        okB.IsDefault = true;
        var cancel = Kit.Button("Cancel", click: () => w!.Close());
        cancel.IsCancel = true;
        var panel = new StackPanel { Spacing = 8 };
        panel.Children.Add(Kit.Text(title, 14, FontWeight.SemiBold));
        panel.Children.Add(new TextBlock { Text = "The variable is saved where you choose, and the request uses {{name}}.", FontSize = 12, TextWrapping = TextWrapping.Wrap }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        panel.Children.Add(Kit.Text("Name", 12, cls: "secondary")); panel.Children.Add(nameBox);
        panel.Children.Add(Kit.Text("Value", 12, cls: "secondary")); panel.Children.Add(valueBox);
        panel.Children.Add(Kit.Text("Save to", 12, cls: "secondary")); panel.Children.Add(where);
        panel.Children.Add(error);
        panel.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 6, 0, 0), Children = { cancel, okB } });
        w = Frame(title, panel, 420);
        w.Opened += (_, _) => { if (name.Length == 0) nameBox.Focus(); else valueBox.Focus(); };
        await w.ShowDialog(owner);
        return result;
    }

    /// Asks for a password (twice when `confirm`). Replaced in the UI check.
    public static Func<Window, string, string, bool, Task<string?>> AskPassword = AskPasswordDialog;

    static async Task<string?> AskPasswordDialog(Window owner, string title, string message, bool confirm)
    {
        var first = new TextBox { PasswordChar = '•', Watermark = "Password" };
        var second = new TextBox { PasswordChar = '•', Watermark = "Repeat the password", IsVisible = confirm };
        var note = new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap }.Res(TextBlock.ForegroundProperty, "TextSecondary");
        var error = new TextBlock { FontSize = 12, IsVisible = false }.Res(TextBlock.ForegroundProperty, "Red");
        string? result = null;
        Window? w = null;
        var okB = Kit.Button(confirm ? "Export" : "Open", cls: "primary", click: () =>
        {
            var pw = first.Text ?? "";
            string? problem = pw.Length < PasswordFile.MinimumPasswordLength && confirm ? PasswordFile.ShortPassword
                : confirm && pw != second.Text ? "The two passwords are different" : null;
            if (problem != null) { error.Text = problem; error.IsVisible = true; return; }
            result = pw; w!.Close();
        });
        okB.IsDefault = true;
        var cancel = Kit.Button("Cancel", click: () => w!.Close());
        cancel.IsCancel = true;
        var panel = new StackPanel { Spacing = 10 };
        panel.Children.Add(Kit.Text(title, 14, FontWeight.SemiBold));
        panel.Children.Add(note);
        panel.Children.Add(first);
        panel.Children.Add(second);
        panel.Children.Add(error);
        panel.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right, Children = { cancel, okB } });
        w = Frame(title, panel, 420);
        w.Opened += (_, _) => first.Focus();
        await w.ShowDialog(owner);
        return result;
    }

    public static async Task<string?> OpenText(Window owner, string title)
    {
        var picked = await owner.StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = title, AllowMultiple = false,
            FileTypeFilter = new[] { new FilePickerFileType("API files") { Patterns = new[] { "*.json", "*.yaml", "*.yml", "*.har", "*.postix", "*.txt", "*.sh" } }, FilePickerFileTypes.All },
        });
        if (picked.FirstOrDefault() is not { } f) return null;
        await using var s = await f.OpenReadAsync();
        using var r = new StreamReader(s);
        return await r.ReadToEndAsync();
    }

    public static async Task<bool> SaveText(Window owner, string title, string suggested, string text)
    {
        var ext = Path.GetExtension(suggested).TrimStart('.');
        var f = await owner.StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions { Title = title, SuggestedFileName = suggested, DefaultExtension = ext.Length > 0 ? ext : "json" });
        if (f == null) return false;
        await using var s = await f.OpenWriteAsync();
        s.SetLength(0);
        await using var w = new StreamWriter(s);
        await w.WriteAsync(text);
        return true;
    }
}
