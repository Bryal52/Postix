import AppKit
import PostixCore
import SwiftUI

extension UICheck {
    /// Runner with a CSV data file: rows load, iterations follow them, each request gets its row; light and dark pictures.
    static func runnerDataChecks(shot: (String) -> String) {
        let seen = SeenRequests()
        let api = MockTransport { r in
            seen.add(r)
            return HTTPResponse(status: 200, headers: [Header("Content-Type", "application/json")], body: Data(#"{"status":"approved"}"#.utf8), durationMs: 35)
        }
        var spec = RequestSpec(); spec.method = "POST"; spec.url = "https://pay.test/v1/transfer?card={{card}}"
        spec.body.mode = .raw; spec.body.raw = #"{"amount": {{amount}}, "note": "{{note}}"}"#
        let post = "pm.test('row ' + pm.info.iteration, () => pm.expect(pm.iterationData.get('card')).to.be.a('string'));"
        let coll = RequestCollection(name: "Payments", items: [.request(SavedRequest(name: "Transfer", spec: spec, scripts: Scripts(post: post)))])
        var ws = Workspace()
        ws.collections = [coll]

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-ui-data-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("transfers.csv")
        try? Data("card,amount,note\n4111111111111111,100,\"Rent, March\"\n5500000000000004,250,Groceries\n6011000000000004,7,\"Coffee \"\"to go\"\"\"\n".utf8).write(to: file)
        let bad = dir.appendingPathComponent("bad.json")
        try? Data(#"{"not":"an array"}"#.utf8).write(to: bad)

        for dark in [false, true] {
            seen.reset()
            let app = AppModel(preview: ws, tabs: [], transport: api)
            app.open(.runner(coll.id))
            let state = app.runnerState(for: app.selectedId)
            if !dark {
                state.loadData(bad)
                expect(state.dataError?.contains("array of objects") == true && state.dataRows.isEmpty, "runner data: a bad file is explained: \(state.dataError ?? "nil")")
            }
            state.loadData(file)
            expect(state.dataRows.count == 3 && state.iterations == 3 && state.dataFile == "transfers.csv" && state.dataError == nil,
                   "runner data: CSV loaded, iterations = rows")
            let w = Win(ContentView(), model: app, dark: dark)
            spin(0.3)
            let plan = RunPlan(collection: coll, iterations: state.iterations, data: state.dataRows)
            state.start(plan, transport: api, cookieJar: app.cookieJar) { app.apply($0) }
            spin(5) { !state.running }
            let urls = seen.all.compactMap { $0.url?.query }
            let bodies = seen.all.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
            if !dark {
                expect(urls == ["card=4111111111111111", "card=5500000000000004", "card=6011000000000004"], "runner data: each iteration sends its row: \(urls)")
                expect(bodies.last == #"{"amount": 7, "note": "Coffee "to go""}"#, "runner data: body filled from the row: \(bodies.last ?? "")")
                expect(state.summary?.passed == 3 && state.summary?.failed == 0, "runner data: pm.iterationData in tests")
            }
            state.selected = state.results.dropFirst().first?.id
            spin(0.4)
            w.snapshot(shot("53-runner-data-\(dark ? "dark" : "light")"))
            // Nothing pushed out of sight: every table column, and every section of the narrow response pane
            if let t = w.all(NSTableView.self).first(where: { $0.numberOfColumns == 6 }), let clip = t.enclosingScrollView?.contentView {
                let end = t.rect(ofColumn: t.numberOfColumns - 1).maxX
                expect(end <= clip.bounds.width + 1, "runner: the Tests column is in view (\(Int(end)) of \(Int(clip.bounds.width)))")
            } else { expect(false, "runner: results table found") }
            expect(cutRows(w).isEmpty, "runner: response sections not cut off: \(cutRows(w))")
        }
    }
}
