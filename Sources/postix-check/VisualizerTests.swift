import Foundation
import PostixCore

extension Tests {
    /// pm.visualizer: the Handlebars-like renderer, the page around it, and set/clear in scripts and runs.
    static func visualizerTests() {
        // 1. Renderer cases: (template, data JSON, expected output)
        let cases: [(String, String, String)] = [
            ("Hi {{name}}!", #"{"name":"Ann"}"#, "Hi Ann!"),
            ("{{a.b.c}}", #"{"a":{"b":{"c":7}}}"#, "7"),
            ("{{missing}}|{{a.missing.deep}}", #"{"a":{}}"#, "|"),
            ("{{html}}", #"{"html":"<b>\"x\" & 'y'=`z`</b>"}"#, "&lt;b&gt;&quot;x&quot; &amp; &#x27;y&#x27;&#x3D;&#x60;z&#x60;&lt;/b&gt;"),
            ("{{{html}}}|{{& html}}", #"{"html":"<b>x</b>"}"#, "<b>x</b>|<b>x</b>"),
            ("{{#each items}}[{{@index}}:{{this}}]{{/each}}", #"{"items":["a","b"]}"#, "[0:a][1:b]"),
            ("{{#each o}}{{@key}}={{this}};{{/each}}", #"{"o":{"x":1,"y":2}}"#, "x=1;y=2;"),
            ("{{#each rows}}<tr><td>{{name}}</td><td>{{../unit}}{{price}}</td></tr>{{/each}}",
             #"{"unit":"$","rows":[{"name":"Tea","price":3},{"name":"<Cake>","price":5}]}"#,
             "<tr><td>Tea</td><td>$3</td></tr><tr><td>&lt;Cake&gt;</td><td>$5</td></tr>"),
            ("{{#each list}}{{#if @first}}first {{/if}}{{name}}{{#unless @last}}, {{/unless}}{{/each}}",
             #"{"list":[{"name":"a"},{"name":"b"},{"name":"c"}]}"#, "first a, b, c"),
            ("{{#each g}}{{name}}:{{#each items}}{{this}}{{@../index}}{{/each}} {{/each}}",
             #"{"g":[{"name":"A","items":[1,2]},{"name":"B","items":[3]}]}"#, "A:1020 B:31 "),
            ("{{#each none}}x{{else}}empty{{/each}}", #"{"none":[]}"#, "empty"),
            ("{{#if ok}}yes{{else}}no{{/if}}/{{#if no}}yes{{else}}no{{/if}}", #"{"ok":true,"no":0}"#, "yes/no"),
            ("{{#if list}}has{{else}}none{{/if}}", #"{"list":[]}"#, "none"),
            ("{{#unless off}}on{{/unless}}", #"{"off":false}"#, "on"),
            ("{{#with user}}{{name}} ({{../site}}){{/with}}", #"{"site":"S","user":{"name":"Bob"}}"#, "Bob (S)"),
            ("{{#each items}}{{@root.title}}-{{this}} {{/each}}", #"{"title":"T","items":[1,2]}"#, "T-1 T-2 "),
            ("a {{! note }}b{{!-- long }} note --}} c", "{}", "a b c"),
            ("<ul>\n  {{~#each x~}}\n  <li>{{this}}</li>\n  {{~/each~}}\n</ul>", #"{"x":[1,2]}"#, "<ul><li>1</li><li>2</li></ul>"),
            ("{{this}}", #""plain""#, "plain"),
            ("{{#each this}}{{id}}{{/each}}", #"[{"id":1},{"id":2}]"#, "12"),
            ("{{lookup map key}}", #"{"map":{"k":"v"},"key":"k"}"#, "v"),
            ("{{n}} {{f}} {{z}}", #"{"n":null,"f":false,"z":0}"#, " false 0"),
            ("Ünïcødé {{s}}", #"{"s":"Привет 👋"}"#, "Ünïcødé Привет 👋"),
        ]
        for (tpl, data, want) in cases {
            let (got, err) = Visualizer.renderBody(template: tpl, dataJSON: data)
            expect(err == nil && got == want, "visualizer \(tpl.prefix(40)) → \(got) (want \(want), error \(err ?? "none"))")
        }
        // Bad templates explain themselves instead of rendering half a page
        for bad in ["{{#each x}}open", "{{/if}}", "{{#if a}}{{/each}}", "{{name"] {
            let (_, err) = Visualizer.renderBody(template: bad, dataJSON: "{}")
            expect(err != nil, "bad template reported: \(bad) → \(err ?? "no error")")
        }

        // 2. The page: utf-8, base style, pm.getData with the data; "</script>" in data can't close the script
        let page = Visualizer.render(template: "<p>{{t}}</p>", dataJSON: #"{"t":"</script><b>"}"#)
        expect(page.error == nil && page.html.hasPrefix("<!DOCTYPE html>") && page.html.contains(#"<meta charset="utf-8">"#), "page head")
        expect(page.html.contains("<p>&lt;/script&gt;&lt;b&gt;</p>"), "page body escaped")
        expect(page.html.contains("getData") && !page.html.contains(#""</script><b>""#) && page.html.contains(#"<\/script>"#),
               "data embedded safely for pm.getData")
        expect(Visualizer.render(template: "{{#if}}", dataJSON: "{}").error != nil, "page error for a bad template")

        // 3. Scripts: set / clear / bad data
        let store = VariableStore()
        let sent = try! CurlParser.parse("curl https://x.io/items")
        let resp = ScriptResponse(code: 200, headers: [Header("Content-Type", "application/json")],
                                  body: Data(#"{"items":[{"id":1,"name":"A"},{"id":2,"name":"B"}]}"#.utf8), responseTime: 5)
        let post = """
        const tpl = `<table><tr><th>ID</th><th>Name</th></tr>{{#each response.items}}<tr><td>{{id}}</td><td>{{name}}</td></tr>{{/each}}</table>`;
        pm.visualizer.set(tpl, { response: pm.response.json() });
        """
        let engine = ScriptEngine(pre: "", post: post, store: store)
        let out = wait { await engine.run(.post, request: ScriptRequest(sent), response: resp, locals: [:], iteration: 0) }
        expect(out.error == nil, "visualizer script ran: \(out.error ?? "")")
        let v = out.visualization
        expect(v?.html.contains("<tr><td>1</td><td>A</td></tr><tr><td>2</td><td>B</td></tr>") == true, "visualizer table rendered: \(v?.html.suffix(160) ?? "nil")")
        expect(v?.data.contains(#""name":"A""#) == true && v?.template.hasPrefix("<table>") == true, "visualizer keeps template and data")

        let cleared = ScriptEngine(pre: "", post: "pm.visualizer.set('<b>x</b>'); pm.visualizer.clear();", store: store)
        let co = wait { await cleared.run(.post, request: ScriptRequest(sent), response: resp, locals: [:], iteration: 0) }
        expect(co.visualization == nil && co.visualizationCleared, "pm.visualizer.clear()")
        let noData = ScriptEngine(pre: "", post: "pm.visualizer.set('<i>{{this}}</i>');", store: store)
        let nd = wait { await noData.run(.post, request: ScriptRequest(sent), response: resp, locals: [:], iteration: 0) }
        expect(nd.visualization?.data == "null" && nd.visualization?.html.contains("<i></i>") == true, "set without data")
        let cyclic = ScriptEngine(pre: "", post: "const a = {}; a.a = a; pm.visualizer.set('x', a);", store: store)
        let cy = wait { await cyclic.run(.post, request: ScriptRequest(sent), response: resp, locals: [:], iteration: 0) }
        expect(cy.error?.contains("pm.visualizer.set") == true && cy.visualization == nil, "cyclic data reported: \(cy.error ?? "nil")")
        let untouched = ScriptEngine(pre: "", post: "pm.test('t', () => {});", store: store)
        let ut = wait { await untouched.run(.post, request: ScriptRequest(sent), response: resp, locals: [:], iteration: 0) }
        expect(ut.visualization == nil && !ut.visualizationCleared, "no visualizer when not used")

        // 4. A run: the request's post-script wins over the collection's; a later clear() removes it
        let server = MockTransport { _ in
            HTTPResponse(status: 200, headers: [Header("Content-Type", "application/json")], body: Data(#"{"n":3}"#.utf8), durationMs: 1)
        }
        let runner = RequestRunner(store: store, transport: server)
        let spec = try! RequestSpec(curl: "curl https://x.io/n")
        let ex = wait {
            await runner.run(.init(spec: spec, scripts: [Scripts(post: "pm.visualizer.set('coll');"),
                                                         Scripts(post: "pm.visualizer.set('<b>{{n}}</b>', pm.response.json());")]))
        }
        expect(ex.visualization?.html.contains("<b>3</b>") == true, "run keeps the last visualizer")
        let ex2 = wait {
            await runner.run(.init(spec: spec, scripts: [Scripts(post: "pm.visualizer.set('coll');"), Scripts(post: "pm.visualizer.clear();")]))
        }
        expect(ex2.visualization == nil, "clear() in a later script removes it")
        let roundTrip = try? JSONDecoder().decode(Execution.self, from: JSONEncoder().encode(ex))
        expect(roundTrip?.visualization == ex.visualization, "visualization saved with the execution")
    }
}
