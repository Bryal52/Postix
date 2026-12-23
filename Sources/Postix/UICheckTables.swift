import AppKit
import PostixCore
import SwiftUI

/// Tables rebuild only the rows that changed. These checks make sure an untouched row still edits its own data.
extension UICheck {
    static func tables(shot: (String) -> String) {
        // Environment: delete the first row, then type into the one that moved up.
        var ws = Workspace()
        let env = RequestEnvironment(name: "Rows", values: ["a", "b", "c"].map { EnvVariable("k\($0)", "value-\($0)") })
        ws.environments = [env]
        let app = AppModel(preview: ws, tabs: [RequestTab()])
        app.open(.environment(env.id))
        let w = Win(ContentView(), model: app)
        func values() -> [String] { app.workspace.environments[0].values.map(\.value) }
        w.type("first", into: w.field(value: "value-a"))
        w.type("second", into: w.field(value: "value-b"))
        expect(values() == ["first", "second", "value-c"], "environment: editing one row, then another, keeps both edits: \(values())")
        app.updateEnvironment(env.id) { $0.values.remove(at: 0) }
        spin(0.3)
        expect(w.type("edited", into: w.field(value: "second")), "environment: row after a deleted one can be edited")
        expect(values() == ["edited", "value-c"], "environment: typing after a delete changes that row only: \(values())")

        // The same with params, headers and form fields (one table, three places it is bound to).
        var tab = RequestTab()
        tab.spec.url = "https://api.test/x?p1=one&p2=two&p3=three"
        tab.spec.headers = [KV("h1", "one"), KV("h2", "two"), KV("h3", "three")]
        tab.spec.body.urlencoded = tab.spec.headers
        tab.spec.body.mode = .urlencoded
        let ra = AppModel(preview: ws, tabs: [tab] + (0..<60).map { _ in RequestTab() }, selected: tab.id)
        let rw = Win(ContentView(), model: ra)
        func check(_ what: String, _ get: () -> [String]) {
            rw.type("1", into: rw.field(value: "one")); rw.type("2", into: rw.field(value: "two"))
            expect(get() == ["1", "2", "three"], "\(what): editing one row, then another, keeps both edits: \(get())")
        }
        func spec() -> RequestSpec { ra.tab(tab.id)!.spec }
        ra.updateTab(tab.id) { $0.editor = .params }; spin(0.3)
        check("params") { spec().params.map(\.value) }
        expect(spec().url == "https://api.test/x?p1=1&p2=2&p3=three", "params: the URL follows: \(spec().url)")

        // Typing in the URL redraws only what it changes: one tab, one parameter.
        spin(0.3)
        let tabsBuilt = TabCell.built, rowsBuilt = KVRow.built
        ra.updateTab(tab.id) { $0.spec.url += "x" }; spin(0.3)
        expect(TabCell.built - tabsBuilt <= 4, "one character in the URL redraws one tab of 61: \(TabCell.built - tabsBuilt)")
        expect((1...3).contains(KVRow.built - rowsBuilt), "one character in the URL redraws one param row: \(KVRow.built - rowsBuilt)")
        expect(rw.field(value: "threex") != nil, "params: the table follows the URL")

        ra.updateTab(tab.id) { $0.editor = .headers }; spin(0.3)
        check("headers") { spec().headers.map(\.value) }
        ra.updateTab(tab.id) { $0.spec.headers.remove(at: 0) }; spin(0.3)
        rw.type("22", into: rw.field(value: "2"))
        expect(spec().headers.map(\.value) == ["22", "three"], "headers: typing after a delete changes that row only: \(spec().headers.map(\.value))")
        ra.updateTab(tab.id) { $0.editor = .body }; spin(0.3)
        check("form body") { spec().body.urlencoded.map(\.value) }
    }
}
