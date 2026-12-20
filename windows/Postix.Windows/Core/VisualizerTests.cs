using System.Text;

namespace Postix.Core;

/// pm.visualizer: the Handlebars-like renderer, the page around it, and set/clear in scripts and runs
/// (the same cases and expected output as VisualizerTests.swift on the Mac).
public static partial class SelfTest
{
    static async Task VisualizerTests(string b)
    {
        var cases = new (string tpl, string data, string want)[]
        {
            ("Hi {{name}}!", "{\"name\":\"Ann\"}", "Hi Ann!"),
            ("{{a.b.c}}", "{\"a\":{\"b\":{\"c\":7}}}", "7"),
            ("{{missing}}|{{a.missing.deep}}", "{\"a\":{}}", "|"),
            ("{{html}}", "{\"html\":\"<b>\\\"x\\\" & 'y'=`z`</b>\"}", "&lt;b&gt;&quot;x&quot; &amp; &#x27;y&#x27;&#x3D;&#x60;z&#x60;&lt;/b&gt;"),
            ("{{{html}}}|{{& html}}", "{\"html\":\"<b>x</b>\"}", "<b>x</b>|<b>x</b>"),
            ("{{#each items}}[{{@index}}:{{this}}]{{/each}}", "{\"items\":[\"a\",\"b\"]}", "[0:a][1:b]"),
            ("{{#each o}}{{@key}}={{this}};{{/each}}", "{\"o\":{\"x\":1,\"y\":2}}", "x=1;y=2;"),
            ("{{#each rows}}<tr><td>{{name}}</td><td>{{../unit}}{{price}}</td></tr>{{/each}}",
             "{\"unit\":\"$\",\"rows\":[{\"name\":\"Tea\",\"price\":3},{\"name\":\"<Cake>\",\"price\":5}]}",
             "<tr><td>Tea</td><td>$3</td></tr><tr><td>&lt;Cake&gt;</td><td>$5</td></tr>"),
            ("{{#each list}}{{#if @first}}first {{/if}}{{name}}{{#unless @last}}, {{/unless}}{{/each}}",
             "{\"list\":[{\"name\":\"a\"},{\"name\":\"b\"},{\"name\":\"c\"}]}", "first a, b, c"),
            ("{{#each g}}{{name}}:{{#each items}}{{this}}{{@../index}}{{/each}} {{/each}}",
             "{\"g\":[{\"name\":\"A\",\"items\":[1,2]},{\"name\":\"B\",\"items\":[3]}]}", "A:1020 B:31 "),
            ("{{#each none}}x{{else}}empty{{/each}}", "{\"none\":[]}", "empty"),
            ("{{#if ok}}yes{{else}}no{{/if}}/{{#if no}}yes{{else}}no{{/if}}", "{\"ok\":true,\"no\":0}", "yes/no"),
            ("{{#if list}}has{{else}}none{{/if}}", "{\"list\":[]}", "none"),
            ("{{#unless off}}on{{/unless}}", "{\"off\":false}", "on"),
            ("{{#with user}}{{name}} ({{../site}}){{/with}}", "{\"site\":\"S\",\"user\":{\"name\":\"Bob\"}}", "Bob (S)"),
            ("{{#each items}}{{@root.title}}-{{this}} {{/each}}", "{\"title\":\"T\",\"items\":[1,2]}", "T-1 T-2 "),
            ("a {{! note }}b{{!-- long }} note --}} c", "{}", "a b c"),
            ("<ul>\n  {{~#each x~}}\n  <li>{{this}}</li>\n  {{~/each~}}\n</ul>", "{\"x\":[1,2]}", "<ul><li>1</li><li>2</li></ul>"),
            ("{{this}}", "\"plain\"", "plain"),
            ("{{#each this}}{{id}}{{/each}}", "[{\"id\":1},{\"id\":2}]", "12"),
            ("{{lookup map key}}", "{\"map\":{\"k\":\"v\"},\"key\":\"k\"}", "v"),
            ("{{n}} {{f}} {{z}}", "{\"n\":null,\"f\":false,\"z\":0}", " false 0"),
            ("Ünïcødé {{s}}", "{\"s\":\"Привет 👋\"}", "Ünïcødé Привет 👋"),
        };
        foreach (var (tpl, data, want) in cases)
        {
            var (got, err) = Visualizer.RenderBody(tpl, data);
            Check(err == null && got == want, $"visualizer {tpl[..Math.Min(40, tpl.Length)]} → {got} (want {want}, error {err ?? "none"})");
        }
        foreach (var bad in new[] { "{{#each x}}open", "{{/if}}", "{{#if a}}{{/each}}", "{{name" })
            Check(Visualizer.RenderBody(bad, "{}").error != null, "bad template reported: " + bad);

        // The page: utf-8, base style, pm.getData with the data; "</script>" in data can't close the script
        var page = Visualizer.Render("<p>{{t}}</p>", "{\"t\":\"</script><b>\"}");
        Check(page.Error == null && page.Html.StartsWith("<!DOCTYPE html>") && page.Html.Contains("<meta charset=\"utf-8\">"), "page head");
        Check(page.Html.Contains("<p>&lt;/script&gt;&lt;b&gt;</p>"), "page body escaped");
        Check(page.Html.Contains("getData") && !page.Html.Contains("\"</script><b>\"") && page.Html.Contains("<\\/script>"), "data embedded safely for pm.getData");
        Check(Visualizer.Render("{{#if}}", "{}").Error != null, "page error for a bad template");

        // Scripts: set / clear / bad data
        var store = new VariableStore(new(), new(), new());
        var req = ScriptRequest.From(new RequestSpec { Url = "https://x.io/items" });
        var resp = new ScriptResponse { Code = 200, Status = "OK", Headers = { new("Content-Type", "application/json") }, Body = "{\"items\":[{\"id\":1,\"name\":\"A\"},{\"id\":2,\"name\":\"B\"}]}", ResponseTime = 5 };
        ScriptOutcome Post(string code) => ScriptRunner.Run(false, code, req, resp, new(), store, new());
        var o = Post("const tpl = `<table><tr><th>ID</th><th>Name</th></tr>{{#each response.items}}<tr><td>{{id}}</td><td>{{name}}</td></tr>{{/each}}</table>`;\npm.visualizer.set(tpl, { response: pm.response.json() });");
        Check(o.Error == null, "visualizer script ran: " + o.Error);
        Check(o.Visualization?.Html.Contains("<tr><td>1</td><td>A</td></tr><tr><td>2</td><td>B</td></tr>") == true, "visualizer table rendered");
        Check(o.Visualization?.Data.Contains("\"name\":\"A\"") == true && o.Visualization.Template.StartsWith("<table>"), "visualizer keeps template and data");
        var co = Post("pm.visualizer.set('<b>x</b>'); pm.visualizer.clear();");
        Check(co.Visualization == null && co.VisualizationCleared, "pm.visualizer.clear()");
        var nd = Post("pm.visualizer.set('<i>{{this}}</i>');");
        Check(nd.Visualization?.Data == "null" && nd.Visualization.Html.Contains("<i></i>"), "set without data");
        var cy = Post("const a = {}; a.a = a; pm.visualizer.set('x', a);");
        Check(cy.Error?.Contains("pm.visualizer.set") == true && cy.Visualization == null, "cyclic data reported: " + cy.Error);
        var ut = Post("pm.test('t', () => {});");
        Check(ut.Visualization == null && !ut.VisualizationCleared, "no visualizer when not used");

        // A run: the request's post-script wins over the collection's; a later clear() removes it
        var spec = new RequestSpec { Url = b + "/echo" };
        var ex = await RequestRunner.Run(new RunInput { Spec = spec, Scripts = { new Scripts { Post = "pm.visualizer.set('coll');" }, new Scripts { Post = "pm.visualizer.set('<b>{{method}}</b>', pm.response.json());" } } }, store, default);
        Check(ex.Visualization?.Html.Contains("<b>GET</b>") == true, "run keeps the last visualizer");
        var ex2 = await RequestRunner.Run(new RunInput { Spec = spec, Scripts = { new Scripts { Post = "pm.visualizer.set('coll');" }, new Scripts { Post = "pm.visualizer.clear();" } } }, store, default);
        Check(ex2.Visualization == null, "clear() in a later script removes it");
        var round = Json.Read<Execution>(Json.Write(ex));
        Check(round?.Visualization?.Html == ex.Visualization?.Html && round?.Visualization?.Template == ex.Visualization?.Template, "visualization saved with the execution");
    }
}
