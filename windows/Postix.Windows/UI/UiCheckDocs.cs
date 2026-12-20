using System.Text;
using System.Text.RegularExpressions;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using Postix.Core;

namespace Postix.UI;

public static partial class UiCheck
{
    /// Collection documentation: the Docs tab of a saved request (Write / Preview), the description in collection settings,
    /// the export dialog, and the exported page itself checked as HTML (no web view in this build): tree, examples, no secrets.
    static void DocsChecks(string dir)
    {
        var login = Curl.Parse("curl -X POST 'https://pay.test/v1/login?client=ios' -H 'Content-Type: application/json' -H 'X-Api-Key: DOCSLIVEKEY' --data-raw '{\"username\":\"ann\",\"password\":\"DOCSPASS\"}'").Spec;
        login.Url = "{{baseUrl}}/v1/login?client=ios";
        login.Auth.Type = AuthType.bearer; login.Auth.Token = "DOCSBEARER";
        var r1 = Node.Request("Log in", login);
        r1.Desc = "Signs the user in.\n\n| Field | Type | Notes |\n|---|---|---|\n| `username` | string | email or phone |\n| `password` | string | at least 8 characters |\n\nReturns a **session token** for the other calls.";
        r1.Examples = new()
        {
            new ResponseExample("200 OK", new ResponseExample.RequestPart { Method = "POST", Url = "{{baseUrl}}/v1/login?client=ios", Headers = { new Header("Content-Type", "application/json") }, Body = "{\"username\":\"ann\",\"password\":\"DOCSPASS\"}" },
                200, new List<Header> { new("Content-Type", "application/json"), new("Set-Cookie", "sid=DOCSCOOKIE") },
                Encoding.UTF8.GetBytes("{\"user\":{\"id\":7,\"name\":\"Ann\"},\"token\":\"DOCSRESPTOKEN\",\"expiresIn\":3600}")) { DurationMs = 84 },
            new ResponseExample("401 Wrong password", new ResponseExample.RequestPart { Method = "POST", Url = "{{baseUrl}}/v1/login" }, 401,
                new List<Header> { new("Content-Type", "application/json") }, Encoding.UTF8.GetBytes("{\"error\":\"invalid_credentials\"}")),
        };
        var r2 = Node.Request("Order details", new RequestSpec { Url = "{{baseUrl}}/v1/orders/:orderId?expand=items" });
        r2.Desc = "One order with its items.";
        var create = new RequestSpec { Method = "POST", Url = "{{baseUrl}}/v1/orders" };
        create.Body.Mode = BodyMode.raw; create.Body.Raw = "{\"items\":[{\"sku\":\"A-1\",\"qty\":2}],\"currency\":\"UZS\"}";
        var r3 = Node.Request("Create order", create);
        var r4 = Node.Request("Cancel order", new RequestSpec { Method = "DELETE", Url = "{{baseUrl}}/v1/orders/:orderId" });
        var authFolder = Node.Folder("Auth", new[] { r1 });
        authFolder.Desc = "Sign in first: every other call needs the token.";
        var ordersFolder = Node.Folder("Orders", new[] { r2, r3, r4 });
        var coll = new RequestCollection { Name = "Shop API", Variables = { new KV("baseUrl", "https://api.shop.test") }, Items = { authFolder, ordersFolder } };
        coll.Desc = "The API behind the **Shop** mobile app.\n\n- JSON everywhere\n- Times are UTC\n\n> Ask the backend team for a test account.";

        foreach (var theme in new[] { "Light", "Dark" })
        {
            App.ApplyTheme(theme);
            var ws = new Workspace();
            ws.Collections.Add(Json.Clone(coll));
            var env = new RequestEnvironment { Name = "Dev", Values = { new("baseUrl", "https://dev.shop.test"), new("apiSecret", "DOCSENVSECRET", EnvValueType.secret) } };
            ws.Environments.Add(env);
            ws.ActiveEnvironmentId = env.Id;
            var s = new AppState(Path.Combine(Path.GetTempPath(), "postix-ui-check-" + Guid.NewGuid().ToString("N")), persist: false);
            s.LoadPreview(ws, Array.Empty<Tab>());
            var w = new MainWindow(s) { Width = 1280, Height = 820 };
            w.Show(); Pump(6);
            var c = s.Workspace.Collections[0];
            var login1 = c.AllNodes().First(n => n.Name == "Log in");
            var tl = theme.ToLowerInvariant();

            // Docs tab of a saved request: Write shows the text, Preview renders it
            s.OpenRequest(c, login1); Pump(3);
            var rv = w.CurrentRequestView;
            rv?.ShowSection("Docs"); Pump(3);
            var box = w.GetVisualDescendants().OfType<TextBox>().FirstOrDefault(x => x.Name == "docsText");
            Expect(box?.Text == login1.Desc, $"docs: the Docs tab shows the saved request's description ({theme})");
            Expect(Texts(w).Contains("Markdown · goes into the exported documentation"), "docs: Docs tab explains where the text goes");
            if (box != null) { box.Text = login1.Desc + "\n\nEdited."; Pump(2); }
            Expect(login1.Desc.EndsWith("Edited."), "docs: editing the Docs tab changes the saved request");
            Shot(w, dir, $"40-docs-tab-{tl}");
            var previewB = w.GetVisualDescendants().OfType<Button>().FirstOrDefault(b => b.Classes.Contains("section") && (b.Content as StackPanel)?.Children.OfType<TextBlock>().FirstOrDefault()?.Text == "Preview");
            previewB?.RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); Pump(3);
            var shown = w.GetVisualDescendants().OfType<SelectableTextBlock>().Select(t => t.Inlines?.Text ?? t.Text ?? "").ToList();
            Expect(shown.Any(x => x.Contains("session token")) && shown.Contains("Field") && shown.Contains("username") && w.GetVisualDescendants().OfType<TextBox>().All(x => x.Name != "docsText"),
                   $"docs: Preview renders the Markdown (table, bold, code) ({theme})");
            Shot(w, dir, $"40-docs-preview-{tl}");

            // An unsaved request can't be documented
            var free = s.NewTab(new RequestSpec { Url = "https://x.test" }); Pump(3);
            w.CurrentRequestView?.ShowSection("Docs"); Pump(3);
            Expect(Texts(w).Contains("Save the request to a collection to document it"), "docs: an unsaved request asks to be saved first");
            s.Close(free); Pump(2);

            // Collection settings: description and the Documentation button
            s.OpenSpecial(TabKind.Collection, c.Id, c.Name); Pump(4);
            Expect(Texts(w).Contains("Description") && w.GetVisualDescendants().OfType<Button>().Any(b => b.Name == "exportDocs"), "docs: collection settings have the description and Documentation");
            var collBox = w.GetVisualDescendants().OfType<TextBox>().FirstOrDefault(x => x.Name == "docsText");
            Expect(collBox?.Text == c.Desc, "docs: collection description shown");
            Shot(w, dir, $"41-docs-collection-{tl}");

            // Export dialog: environment, Fill in values, Export (the save path is injected: no file picker)
            var outFile = Path.Combine(Path.GetTempPath(), "postix-docs-" + Guid.NewGuid().ToString("N") + ".html");
            var keep = DocsUi.ChooseFile;
            DocsUi.ChooseFile = (_, name) => Task.FromResult<string?>(name.EndsWith(".html") ? outFile : null);
            string? written = null;
            var sheet = DocsUi.ExportPanel(s, c, async (envId, fill) =>
            {
                var html = s.DocumentationHtml(c.Id, envId, fill);
                var path = await DocsUi.ChooseFile(w, CollectionDocs.FileName(c));
                if (html == null || path == null) return "no file";
                await File.WriteAllTextAsync(path, html);
                written = html;
                return null;
            }, () => { });
            var sw = new Window { Width = 500, Height = 330, Content = new Border { Padding = new Avalonia.Thickness(20), Child = sheet } };
            sw.Show(); Pump(4);
            var envBox = sw.GetVisualDescendants().OfType<ComboBox>().First(x => x.Name == "docsEnvironment");
            var fillBox = sw.GetVisualDescendants().OfType<CheckBox>().First(x => x.Name == "docsFill");
            Expect(envBox.SelectedIndex == 1 && fillBox.IsEnabled, "docs: export starts with the active environment");
            fillBox.IsChecked = true;
            Shot(sw, dir, $"42-docs-export-{tl}");
            sw.GetVisualDescendants().OfType<Button>().First(b => b.Name == "docsExport").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            for (int i = 0; i < 50 && written == null; i++) { Thread.Sleep(10); Pump(1); }
            DocsUi.ChooseFile = keep;
            sw.Close();
            Expect(written != null && File.Exists(outFile) && File.ReadAllText(outFile) == written, "docs: Export writes the page where chosen");
            envBox.SelectedIndex = 0; Pump(1);
            Expect(!fillBox.IsEnabled && fillBox.IsChecked == false, "docs: no environment → nothing to fill in");

            // The page itself, as HTML
            var page = written ?? "";
            Expect(Regex.Matches(page, "<li class=\"nr\"").Count == 4 && Regex.Matches(page, "<li class=\"nf\"").Count == 2, "docs page: tree has the 4 requests in 2 folders");
            Expect(Regex.Matches(page, "<article class=\"req\"").Count == 4 && Regex.Matches(page, "</article>").Count == 4
                   && Regex.Matches(page, "<section class=\"folder\"").Count == Regex.Matches(page, "</section>").Count, "docs page: sections balanced");
            Expect(Regex.Matches(page, "<details class=\"ex\">").Count == 2 && page.Contains("401 Wrong password") && page.Contains("&quot;expiresIn&quot;: 3600"), "docs page: both examples with pretty bodies");
            Expect(page.Contains("https://dev.shop.test/v1/orders") && page.Contains("Environment: <b>Dev</b> · values filled in"), "docs page: values filled from Dev");
            var leaked = new[] { "DOCSLIVEKEY", "DOCSPASS", "DOCSBEARER", "DOCSCOOKIE", "DOCSRESPTOKEN", "DOCSENVSECRET" }.Where(page.Contains).ToList();
            Expect(leaked.Count == 0, "docs page: no secret on the page: " + string.Join(", ", leaked));
            Expect(page.Contains("<strong>session token</strong>") && page.Contains("<code>username</code>") && page.Contains("Sign in first"), "docs page: descriptions rendered");
            Expect(page.Contains("id=\"q\"") && page.Contains("@media print") && page.Contains("prefers-color-scheme:dark"), "docs page: search, print and dark styles");
            try { File.Delete(outFile); } catch { }

            // Postman export carries the descriptions
            var pm = Postman.ExportCollection(c);
            Expect(pm.Contains("\"description\"") && pm.Contains("Sign in first"), "docs: descriptions go into Postman export");
            w.Close(); Pump(2);
        }
    }
}
