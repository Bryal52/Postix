using System.Net;
using System.Text.RegularExpressions;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Postix.Core;

namespace Postix.UI;

/// Collection documentation on Windows: descriptions (Docs tab, collection and folder), the export dialog, a Markdown preview.
public static class DocsUi
{
    // MARK: Model

    public static Node? SavedNode(this AppState s, Tab t) =>
        t.NodeId is Guid id ? s.Workspace.CollectionContaining(id)?.Find(id) : null;

    /// The collection's documentation page, as exported.
    public static string? DocumentationHtml(this AppState s, Guid collectionId, Guid? environmentId, bool fill)
    {
        var c = s.Workspace.Collections.FirstOrDefault(x => x.Id == collectionId);
        if (c == null) return null;
        var env = environmentId is Guid id ? s.Workspace.Environments.FirstOrDefault(e => e.Id == id) : null;
        return CollectionDocs.Html(c, new CollectionDocs.Options { Environment = env, FillValues = fill && env != null, Globals = s.Workspace.Globals });
    }

    /// Where to save; the UI check swaps it for a temporary path instead of a file picker.
    public static Func<Window, string, Task<string?>> ChooseFile = async (owner, name) =>
    {
        var f = await owner.StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions
        {
            Title = "Export documentation", SuggestedFileName = name, DefaultExtension = "html",
            FileTypeChoices = new[] { new FilePickerFileType("HTML page") { Patterns = new[] { "*.html" } } },
        });
        return f?.TryGetLocalPath();
    };

    // MARK: Export dialog

    /// The export dialog's content: environment, "Fill in values", Cancel / Export….
    public static Control ExportPanel(AppState s, RequestCollection c, Func<Guid?, bool, Task<string?>> export, Action cancel)
    {
        var panel = new StackPanel { Spacing = 14, Width = 440 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        var icon = Kit.Icon(Icons.File, 20); icon.Res(PathIcon.ForegroundProperty, "Accent");
        head.Children.Add(icon);
        var titles = new StackPanel { Spacing = 2 };
        titles.Children.Add(Kit.Text("Export Documentation", 15, FontWeight.SemiBold));
        titles.Children.Add(new TextBlock { Text = c.Name, FontSize = 12 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        head.Children.Add(titles);
        panel.Children.Add(head);
        panel.Children.Add(new TextBlock
        {
            Text = "One HTML page with every request, its parameters, body, code samples and saved examples. It opens in any browser, works offline and can be printed.",
            FontSize = 12, TextWrapping = TextWrapping.Wrap,
        }.Res(TextBlock.ForegroundProperty, "TextSecondary"));

        var envs = new List<(string name, Guid? id)> { ("None", null) };
        envs.AddRange(s.Workspace.Environments.Select(e => (e.Name, (Guid?)e.Id)));
        var envBox = new ComboBox { ItemsSource = envs.Select(e => e.name).ToList(), Width = 220, Name = "docsEnvironment" };
        envBox.SelectedIndex = Math.Max(0, envs.FindIndex(e => e.id == s.Workspace.ActiveEnvironmentId));
        var fill = new CheckBox { Content = "Fill in values from the environment", Name = "docsFill" };
        void SyncFill() { fill.IsEnabled = envBox.SelectedIndex > 0; if (!fill.IsEnabled) fill.IsChecked = false; }
        envBox.SelectionChanged += (_, _) => SyncFill();
        SyncFill();
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*"), RowDefinitions = new RowDefinitions("Auto,Auto") };
        var envLabel = new TextBlock { Text = "Environment", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) }.Res(TextBlock.ForegroundProperty, "TextSecondary");
        grid.Children.Add(envLabel);
        Grid.SetColumn(envBox, 1); grid.Children.Add(envBox);
        fill.Margin = new Thickness(0, 10, 0, 0);
        Grid.SetColumn(fill, 1); Grid.SetRow(fill, 1); grid.Children.Add(fill);
        panel.Children.Add(grid);

        var note = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var lockIcon = Kit.Icon(Icons.Lock, 13); lockIcon.Res(PathIcon.ForegroundProperty, "Green");
        note.Children.Add(lockIcon);
        note.Children.Add(new TextBlock
        {
            Text = "Secret variables, passwords, tokens, keys and cookies are never included — they stay as {{variables}} or <hidden>.",
            FontSize = 11.5, TextWrapping = TextWrapping.Wrap, MaxWidth = 410,
        }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        panel.Children.Add(note);
        var error = new TextBlock { FontSize = 11.5, IsVisible = false, TextWrapping = TextWrapping.Wrap }.Res(TextBlock.ForegroundProperty, "Red");
        panel.Children.Add(error);

        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
        var cancelB = Kit.Button("Cancel", click: cancel); cancelB.IsCancel = true;
        var exportB = Kit.Button("Export…", cls: "primary", click: async () =>
        {
            var problem = await export(envs[Math.Max(0, envBox.SelectedIndex)].id, fill.IsChecked == true);
            error.Text = problem ?? ""; error.IsVisible = problem != null;
        });
        exportB.IsDefault = true; exportB.Name = "docsExport";
        buttons.Children.Add(cancelB); buttons.Children.Add(exportB);
        panel.Children.Add(buttons);
        return panel;
    }

    /// Collection → "Export Documentation (HTML)…": environment, then where to save. True when saved.
    public static async Task<bool> Export(Window owner, AppState s, RequestCollection c)
    {
        var saved = false;
        Window? w = null;
        var content = ExportPanel(s, c, async (env, fill) =>
        {
            var html = s.DocumentationHtml(c.Id, env, fill);
            if (html == null) return "The collection is gone";
            var path = await ChooseFile(w!, CollectionDocs.FileName(c));
            if (path == null) return null;
            try
            {
                await File.WriteAllTextAsync(path, html);
                Log.Info("export", $"Exported documentation of a collection ({html.Length >> 10} KB)");
                saved = true;
                w!.Close();
                return null;
            }
            catch (Exception e)
            {
                Log.Error("export", "Could not export documentation: " + e.Message);
                return "Could not save: " + e.Message;
            }
        }, () => w!.Close());
        w = new Window
        {
            Title = "Export Documentation", SizeToContent = SizeToContent.WidthAndHeight, CanResize = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, ShowInTaskbar = false,
            Content = new Border { Padding = new Thickness(20), Child = content },
        };
        await w.ShowDialog(owner);
        return saved;
    }

    // MARK: Descriptions

    /// Markdown text with Write / Preview.
    public static Control DescriptionEditor(string text, Action<string> set, string placeholder = "Describe it in Markdown: what it does, fields, errors…", bool preview = false)
    {
        var current = text;
        var root = new Grid { RowDefinitions = new RowDefinitions("Auto,*") };
        var bar = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), Margin = new Thickness(0, 0, 0, 8) };
        var tabsHost = new ContentControl();
        bar.Children.Add(tabsHost);
        var hint = new TextBlock { Text = "Markdown · goes into the exported documentation", FontSize = 11, VerticalAlignment = VerticalAlignment.Center }.Res(TextBlock.ForegroundProperty, "TextTertiary");
        Grid.SetColumn(hint, 2); bar.Children.Add(hint);
        root.Children.Add(bar);
        var body = new ContentControl();
        Grid.SetRow(body, 1);
        root.Children.Add(body);
        void Show(bool pv)
        {
            tabsHost.Content = Kit.Sections(new[] { ("Write", (string?)null), ("Preview", null) }, pv ? "Preview" : "Write", n => Show(n == "Preview"));
            if (pv)
            {
                var view = MarkdownView.Build(current);
                view.Margin = new Thickness(14, 10);
                body.Content = new Border
                {
                    CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1),
                    Child = new ScrollViewer { Content = view },
                }.Res(Border.BackgroundProperty, "Surface").Res(Border.BorderBrushProperty, "Border");
            }
            else
            {
                var tb = new TextBox { Text = current, Watermark = placeholder, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 120, Name = "docsText" };
                tb.Classes.Add("code");
                tb.TextChanged += (_, _) => { current = tb.Text ?? ""; set(current); };
                body.Content = tb;
            }
        }
        Show(preview);
        return root;
    }

    /// The request editor's Docs section: the saved request's description.
    public static Control RequestDocsSection(AppState s, Tab t)
    {
        if (s.SavedNode(t) is { } node)
            return DescriptionEditor(node.Desc, v => { node.Desc = v; s.WorkspaceEdited(redraw: false); });
        var empty = new StackPanel { Spacing = 6, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 30) };
        var icon = Kit.Icon(Icons.File, 22); icon.Res(PathIcon.ForegroundProperty, "TextTertiary"); icon.HorizontalAlignment = HorizontalAlignment.Center;
        empty.Children.Add(icon);
        empty.Children.Add(new TextBlock { Text = "Save the request to a collection to document it" }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        return empty;
    }

    /// A folder's description in its own dialog (folders have no settings tab on Windows).
    public static async Task EditFolderDescription(Window owner, AppState s, Node folder)
    {
        Window? w = null;
        var text = folder.Desc;
        var panel = new Grid { RowDefinitions = new RowDefinitions("Auto,*,Auto"), Width = 560, Height = 380 };
        panel.Children.Add(new TextBlock { Text = "Description of " + folder.Name, FontSize = 14, FontWeight = FontWeight.SemiBold, Margin = new Thickness(0, 0, 0, 10) });
        var editor = DescriptionEditor(text, v => text = v);
        Grid.SetRow(editor, 1); panel.Children.Add(editor);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 12, 0, 0) };
        var cancel = Kit.Button("Cancel", click: () => w!.Close()); cancel.IsCancel = true;
        var save = Kit.Button("Save", cls: "primary", click: () => { folder.Desc = text; s.WorkspaceEdited(redraw: false); w!.Close(); });
        buttons.Children.Add(cancel); buttons.Children.Add(save);
        Grid.SetRow(buttons, 2); panel.Children.Add(buttons);
        w = new Window
        {
            Title = "Folder Description", SizeToContent = SizeToContent.WidthAndHeight, CanResize = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, ShowInTaskbar = false,
            Content = new Border { Padding = new Thickness(18), Child = panel },
        };
        await w.ShowDialog(owner);
    }

    /// Description and "Documentation" for the collection settings tab.
    public static Control CollectionSection(Func<Window?> owner, AppState s, RequestCollection c)
    {
        var box = new StackPanel { Spacing = 8 };
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        head.Children.Add(Kit.Text("Description", 13, FontWeight.SemiBold));
        var docs = Kit.Button("Documentation", Icons.File, null, "Export one HTML page documenting every request", () =>
        {
            if (owner() is { } w) _ = Export(w, s, c);
        });
        docs.Name = "exportDocs";
        Grid.SetColumn(docs, 1); head.Children.Add(docs);
        box.Children.Add(head);
        var editor = DescriptionEditor(c.Desc, v => { c.Desc = v; s.WorkspaceEdited(redraw: false); });
        editor.Height = 220;
        box.Children.Add(editor);
        return box;
    }
}

/// Rendered Markdown with Avalonia text, from the same HTML the documentation page uses.
public static class MarkdownView
{
    static FontFamily Mono => (FontFamily)Application.Current!.FindResource("Mono")!;
    static readonly Regex Token = new(@"<(/?)([a-z0-9]+)([^>]*)>|([^<]+)", RegexOptions.Compiled);

    sealed class El
    {
        public string Tag = "";
        public string Attrs = "";
        public List<object> Kids = new();   // El or string
    }

    static El Parse(string html)
    {
        var root = new El { Tag = "root" };
        var stack = new Stack<El>();
        stack.Push(root);
        foreach (Match m in Token.Matches(html))
        {
            if (m.Groups[4].Success) { stack.Peek().Kids.Add(WebUtility.HtmlDecode(m.Groups[4].Value)); continue; }
            var tag = m.Groups[2].Value;
            if (m.Groups[1].Value == "/")
            {
                if (stack.Count > 1 && stack.Any(e => e.Tag == tag)) while (stack.Pop().Tag != tag) { }
                continue;
            }
            var el = new El { Tag = tag, Attrs = m.Groups[3].Value };
            stack.Peek().Kids.Add(el);
            if (tag is not ("br" or "hr")) stack.Push(el);
        }
        return root;
    }

    public static Control Build(string markdown)
    {
        var panel = new StackPanel { Spacing = 8 };
        if (markdown.Trim().Length == 0)
        {
            panel.Children.Add(new TextBlock { Text = "Nothing written yet.", FontSize = 13 }.Res(TextBlock.ForegroundProperty, "TextTertiary"));
            return panel;
        }
        foreach (var k in Parse(Markdown.Html(markdown)).Kids) if (k is El e) panel.Children.Add(Block(e));
        return panel;
    }

    static Control Block(El e)
    {
        switch (e.Tag)
        {
            case "h1" or "h2" or "h3" or "h4" or "h5" or "h6":
                var size = e.Tag switch { "h1" => 21.0, "h2" => 18.0, "h3" => 16.0, _ => 14.0 };
                var h = Text(e, size);
                h.FontWeight = FontWeight.SemiBold; h.Margin = new Thickness(0, 6, 0, 0);
                return h;
            case "p": return Text(e, 13.5);
            case "ul" or "ol":
                var list = new StackPanel { Spacing = 3 };
                var n = 0;
                foreach (var li in e.Kids.OfType<El>().Where(x => x.Tag == "li"))
                {
                    n++;
                    var row = new Grid { ColumnDefinitions = new ColumnDefinitions("22,*") };
                    row.Children.Add(new TextBlock { Text = e.Tag == "ol" ? n + "." : "•", FontSize = 13.5 }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
                    var t = Text(li, 13.5); Grid.SetColumn(t, 1); row.Children.Add(t);
                    list.Children.Add(row);
                }
                return list;
            case "pre":
                var code = new SelectableTextBlock { Text = PlainText(e), FontFamily = Mono, FontSize = 12.5, TextWrapping = TextWrapping.Wrap };
                return new Border { Child = code, Padding = new Thickness(12, 10), CornerRadius = new CornerRadius(8) }.Res(Border.BackgroundProperty, "SurfaceAlt");
            case "blockquote":
                var inner = new StackPanel { Spacing = 6 };
                foreach (var k in e.Kids.OfType<El>()) inner.Children.Add(Block(k));
                var quote = new Border { Child = inner, BorderThickness = new Thickness(3, 0, 0, 0), Padding = new Thickness(12, 2, 0, 2) }.Res(Border.BorderBrushProperty, "BorderStrong");
                return quote;
            case "hr": return Kit.HLine();
            case "table": return Table(e);
            default: return Text(e, 13.5);
        }
    }

    static Control Table(El table)
    {
        var rows = new List<(El row, bool head)>();
        foreach (var part in table.Kids.OfType<El>())
            foreach (var tr in part.Kids.OfType<El>().Where(x => x.Tag == "tr")) rows.Add((tr, part.Tag == "thead"));
        var cols = rows.Count == 0 ? 0 : rows.Max(r => r.row.Kids.OfType<El>().Count());
        var g = new Grid();
        for (int c = 0; c < cols; c++) g.ColumnDefinitions.Add(new ColumnDefinition(GridLength.Auto));
        for (int r = 0; r < rows.Count; r++)
        {
            g.RowDefinitions.Add(new RowDefinition(GridLength.Auto));
            var cells = rows[r].row.Kids.OfType<El>().ToList();
            for (int c = 0; c < cells.Count; c++)
            {
                var t = Text(cells[c], 13);
                if (rows[r].head) t.FontWeight = FontWeight.SemiBold;
                if (cells[c].Attrs.Contains("center")) t.TextAlignment = TextAlignment.Center;
                else if (cells[c].Attrs.Contains("right")) t.TextAlignment = TextAlignment.Right;
                var cell = new Border { Child = t, Padding = new Thickness(9, 4), BorderThickness = new Thickness(c == 0 ? 1 : 0, r == 0 ? 1 : 0, 1, 1) }.Res(Border.BorderBrushProperty, "Border");
                if (rows[r].head) cell.Res(Border.BackgroundProperty, "SurfaceAlt");
                Grid.SetRow(cell, r); Grid.SetColumn(cell, c);
                g.Children.Add(cell);
            }
        }
        return new Border { Child = g, HorizontalAlignment = HorizontalAlignment.Left };
    }

    static string PlainText(El e) => string.Concat(e.Kids.Select(k => k is string s ? s : PlainText((El)k)));

    static SelectableTextBlock Text(El e, double size)
    {
        var tb = new SelectableTextBlock { FontSize = size, TextWrapping = TextWrapping.Wrap };
        tb.Res(SelectableTextBlock.ForegroundProperty, "Text");
        tb.Inlines ??= new InlineCollection();
        foreach (var k in e.Kids) tb.Inlines.Add(Inline(k));
        return tb;
    }

    static Inline Inline(object k)
    {
        if (k is string s) return new Run(s);
        var e = (El)k;
        switch (e.Tag)
        {
            case "br": return new LineBreak();
            case "code": return new Run(PlainText(e)) { FontFamily = Mono, Background = Kit.Brush("SurfaceAlt") };
            case "strong": return Wrap(new Bold(), e);
            case "em": return Wrap(new Italic(), e);
            case "del": var d = Wrap(new Span(), e); d.TextDecorations = TextDecorations.Strikethrough; return d;
            case "a":
                var a = Wrap(new Span(), e);
                a.Foreground = Kit.Brush("Accent"); a.TextDecorations = TextDecorations.Underline;
                return a;
            default: return Wrap(new Span(), e);
        }
    }

    static Span Wrap(Span span, El e)
    {
        foreach (var k in e.Kids) span.Inlines.Add(Inline(k));
        return span;
    }
}
