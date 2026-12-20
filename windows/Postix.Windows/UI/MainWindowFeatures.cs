using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Postix.Core;

namespace Postix.UI;

/// Ctrl+K search, examples in the tree, Save as Example and Compare with… (the window's part of them).
public sealed partial class MainWindow
{
    Grid layers = null!;
    public SearchPanel? SearchView { get; private set; }

    public void ToggleSearch() { if (SearchView != null) CloseSearch(); else ShowSearch(); }

    void CloseSearchIfOpen() { if (SearchView != null) CloseSearch(); }

    public SearchPanel ShowSearch()
    {
        if (SearchView != null) return SearchView;
        var p = new SearchPanel(s, this);
        p.Closed += CloseSearch;
        SearchView = p;
        layers.Children.Add(p);
        return p;
    }

    public void CloseSearch()
    {
        if (SearchView == null) return;
        layers.Children.Remove(SearchView);
        SearchView = null;
    }

    /// A saved example under its request: opens read-only.
    Control ExampleRow(ResponseExample e, int indent)
    {
        var content = new Grid { ColumnDefinitions = new ColumnDefinitions("20,*,Auto") };
        var icon = Kit.Icon(Icons.Example, 12); icon.Foreground = Kit.StatusBrush(e.Status); icon.HorizontalAlignment = HorizontalAlignment.Left;
        content.Children.Add(icon);
        var name = Kit.Text(e.Name, 12.5); Grid.SetColumn(name, 1); content.Children.Add(name);
        var st = new TextBlock { Text = e.Status.ToString(), FontSize = 10.5, FontWeight = FontWeight.SemiBold, Foreground = Kit.StatusBrush(e.Status), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0, 0, 0) };
        Grid.SetColumn(st, 2); content.Children.Add(st);
        var row = Row(content, () => s.Selected?.Kind == TabKind.Example && s.Selected.TargetId == e.Id, () => s.OpenExample(e.Id), Math.Max(0, indent - 18) + 46);
        ToolTip.SetTip(row, "Example · " + e.Status);
        row.ContextMenu = Kit.LazyMenu(() => new object[] {
                Item("Open", () => s.OpenExample(e.Id)),
                Item("Rename", async () => { if (await Dialogs.Ask(this, "Rename", "Example name", e.Name, "Rename") is { } x) s.RenameExample(e.Id, x); }),
                Item("Delete", async () => { if (await Dialogs.Confirm(this, $"Delete “{e.Name}”?", "The example is removed from its request.")) s.DeleteExample(e.Id); }),
            });
        return row;
    }

    /// Asks for a name (default "201 Created") and saves the tab's response under its request.
    public async Task<Guid?> SaveAsExample(Tab t)
    {
        if (s.ExampleBlocker(t) is { } why) { ShowToast(why); return null; }
        var r = t.Execution!.Response!;
        var name = await Dialogs.Ask(this, "Save as Example", "Example name", $"{r.Status} {Http.Reason(r.Status)}".Trim(), "Save");
        if (name == null) return null;
        var id = s.SaveExample(t, name);
        if (id != null && t.NodeId is Guid nid)
        {
            Expanded.Add(nid);
            if (s.Workspace.CollectionContaining(nid) is { } c) { Expanded.Add(c.Id); foreach (var f in c.PathTo(nid)) Expanded.Add(f.Id); }
            RenderSidebar();
            ShowToast("Saved as an example of “" + t.Title + "”");
        }
        return id;
    }

    public CompareWindow? LastCompare { get; private set; }

    public async Task OpenCompare(Tab t)
    {
        LastCompare = new CompareWindow(s, t);
        await LastCompare.ShowDialog(this);
    }
}
