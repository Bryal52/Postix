import Foundation
import PostixCore

extension Tests {
    static func cookieTests() {
        let jar = CookieJar()
        let site = URL(string: "https://shop.test/api/login")!
        jar.store([Header("Set-Cookie", "session=abc123; Path=/; HttpOnly"),
                   Header("Set-Cookie", "theme=dark; Path=/api; Max-Age=3600"),
                   Header("Set-Cookie", "wide=1; Domain=shop.test; Path=/"),
                   Header("Set-Cookie", "old=x; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT")], from: site)
        check(jar.header(for: URL(string: "https://shop.test/api/items")!) == "theme=dark; session=abc123; wide=1"
              || jar.header(for: URL(string: "https://shop.test/api/items")!) == "theme=dark; wide=1; session=abc123",
              "cookies: sent back to the same site, longest path first: \(jar.header(for: URL(string: "https://shop.test/api/items")!) ?? "nil")")
        check(jar.header(for: URL(string: "https://shop.test/other")!).map { !$0.contains("theme") } == true, "cookies: Path is respected")
        check(jar.header(for: URL(string: "https://api.shop.test/")!) == "wide=1", "cookies: Domain cookies go to subdomains, host-only ones don't")
        check(jar.header(for: URL(string: "https://evil.test/")!) == nil, "cookies: never to another site")
        check(!jar.all().contains { $0.name == "old" }, "cookies: an expired Set-Cookie is not kept")
        jar.store([Header("Set-Cookie", "session=; Path=/; Max-Age=0")], from: site)
        check(!jar.all().contains { $0.name == "session" }, "cookies: Max-Age=0 deletes")
        jar.store([Header("set-cookie", "a=1, b=2; Path=/")], from: site)
        check(jar.all().contains { $0.name == "a" } && jar.all().contains { $0.name == "b" }, "cookies: a comma-joined Set-Cookie header")
        jar.store([Header("Set-Cookie", "sec=1; Secure; Path=/")], from: site)
        check(jar.header(for: URL(string: "http://shop.test/")!)?.contains("sec=") == false, "cookies: Secure only over https")

        // Persisted; sealed when a key is given; set/unset/clear
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-cookies-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cookies.json")
        let key = SymmetricKeyForTests.make()
        let j1 = CookieJar(file: file, key: { key })
        j1.set(URL(string: "https://bank.test")!, name: "token", value: "SECRET-COOKIE-VALUE")
        let raw = (try? Data(contentsOf: file)) ?? Data()
        check(!raw.isEmpty && !String(decoding: raw, as: UTF8.self).contains("SECRET-COOKIE-VALUE") && SealedFile.isSealed(raw), "cookies: the jar file is sealed with a key")
        let plainFile = dir.appendingPathComponent("plain.json")
        CookieJar(file: plainFile).set(URL(string: "https://bank.test")!, name: "t", value: "v")
        check(CookieJar(file: plainFile).header(for: URL(string: "https://bank.test/x")!) == "t=v", "cookies: kept between launches")
        let j2 = CookieJar()
        let b = URL(string: "https://b.test/x")!
        j2.set(b, name: "one", value: "1"); j2.set(b, name: "two", value: "2")
        j2.unset(b, name: "one")
        check(j2.header(for: b) == "two=2", "cookies: unset")
        j2.clear(b)
        check(j2.header(for: b) == nil, "cookies: clear")

        // On Send: Cookie header from the jar, Set-Cookie kept; pm.cookies and pm.cookies.jar() in scripts
        let seen = SeenBox()
        let mock = MockTransport { r in
            seen.add(r)
            return HTTPResponse(status: 200, headers: [Header("Set-Cookie", "sid=s-1; Path=/"), Header("Content-Type", "text/plain")], body: Data("ok".utf8), durationMs: 1)
        }
        let runner = RequestRunner(store: VariableStore(), transport: mock)
        let rj = CookieJar()
        runner.cookieJar = rj
        var spec = RequestSpec(); spec.url = "https://app.test/a"
        let post = """
        pm.test('from response', () => pm.expect(pm.cookies.get('sid')).to.eql('s-1'));
        pm.test('has', () => pm.expect(pm.cookies.has('sid') && !pm.cookies.has('nope')).to.be.true);
        pm.test('object', () => pm.expect(pm.cookies.toObject().sid).to.eql('s-1'));
        const jar = pm.cookies.jar();
        jar.set('https://app.test', 'fromScript', 'v1', (err) => pm.test('set', () => pm.expect(err).to.eql(null)));
        jar.get('https://app.test', 'fromScript', (err, v) => pm.test('get', () => pm.expect(v).to.eql('v1')));
        jar.getAll('https://app.test/a', (err, all) => pm.test('getAll', () => pm.expect(all.map(c => c.name).sort()).to.eql(['fromScript', 'sid'])));
        jar.unset('https://app.test', 'fromScript', (err) => {
          jar.get('https://app.test', 'fromScript', (e2, v) => pm.test('unset', () => pm.expect(v).to.eql(undefined)));
        });
        """
        let ex1 = waitFor { await runner.run(.init(spec: spec, scripts: [Scripts(post: post)])) }
        let failed = ex1?.tests.filter { !$0.passed }.map { "\($0.name): \($0.error ?? "")" } ?? ["no run"]
        check(ex1?.tests.count == 7 && failed.isEmpty, "cookies: pm.cookies and pm.cookies.jar() in scripts: \(failed) \(ex1?.scriptError ?? "")")
        check(seen.last?.value(forHTTPHeaderField: "Cookie") == nil, "cookies: nothing to send on the first request")
        _ = waitFor { await runner.run(.init(spec: spec)) }
        check(seen.last?.value(forHTTPHeaderField: "Cookie") == "sid=s-1", "cookies: sent back on the next request: \(seen.last?.value(forHTTPHeaderField: "Cookie") ?? "nil")")
        var own = spec; own.headers = [KV("Cookie", "mine=1")]
        _ = waitFor { await runner.run(.init(spec: own)) }
        check(seen.last?.value(forHTTPHeaderField: "Cookie") == "mine=1", "cookies: a Cookie header you set wins")
        let noJar = waitFor { await RequestRunner(store: VariableStore(), transport: mock).run(.init(spec: spec, scripts: [Scripts(post: "pm.cookies.jar().get('https://app.test','sid',(e,v)=>pm.test('no jar', ()=>pm.expect(String(e)).to.include('not available')));\npm.test('resp', ()=>pm.expect(pm.cookies.get('sid')).to.eql('s-1'));")])) }
        check(noJar?.tests.allSatisfy(\.passed) == true && noJar?.tests.count == 2, "cookies: without a jar, pm.cookies still reads the response and jar() says why")
    }

    static func runDataTests() {
        // CSV, RFC 4180
        let csv = "\u{FEFF}card,amount,note\r\n4111,100,\"plain\"\r\n5500,\"2,50\",\"says \"\"hi\"\"\"\n6011,7,\"two\nlines\"\n\n"
        let rows = (try? RunData.parse(Data(csv.utf8), fileName: "cards.csv")) ?? []
        check(rows.count == 3 && rows[0].keys == ["card", "amount", "note"], "data: CSV rows and columns (BOM dropped): \(rows.map(\.values))")
        check(rows.count == 3 && rows[1].values["amount"] == "2,50" && rows[1].values["note"] == #"says "hi""#, "data: quoted commas and escaped quotes")
        check(rows.count == 3 && rows[2].values["note"] == "two\nlines", "data: a line break inside quotes")
        let ragged = (try? RunData.parse(Data("a,b\n1\n2,3,4\n".utf8), fileName: "x.csv")) ?? []
        check(ragged.count == 2 && ragged[0].values["b"] == "" && ragged[1].values["b"] == "3", "data: short and long rows")
        check((try? RunData.parse(Data("a,b\n\"open,1\n".utf8), fileName: "x.csv")) == nil, "data: an unclosed quote is an error")
        check((try? RunData.parse(Data("a,b\n".utf8), fileName: "x.csv")) == nil, "data: a header without rows is an error")

        // JSON keeps types for scripts
        let json = #"[{"user":"ann","age":31,"vip":true,"tags":["a","b"]},{"user":"bob","age":40,"vip":false,"tags":[]}]"#
        let jr = (try? RunData.parse(Data(json.utf8), fileName: "users.json")) ?? []
        check(jr.count == 2 && jr[0].values["age"] == "31" && jr[0].values["vip"] == "true" && jr[0].values["tags"] == #"["a","b"]"#, "data: JSON rows as text for {{variables}}")
        check((try? RunData.parse(Data(#"{"a":1}"#.utf8), fileName: "x.json")).map { _ in false } ?? true, "data: a JSON object (not an array) is refused")
        check((try? RunData.parse(Data("[1,2]".utf8), fileName: "x.json")) == nil, "data: JSON rows must be objects")

        // Runner over 3 rows: {{columns}}, pm.iterationData, pm.info, precedence (local > data > environment > collection > globals)
        let seen = SeenBox()
        let mock = MockTransport { r in seen.add(r); return HTTPResponse(status: 200, headers: [], body: Data("{}".utf8), durationMs: 1) }
        var spec = RequestSpec(); spec.method = "POST"; spec.url = "https://pay.test/{{card}}?amount={{amount}}&env={{who}}&local={{loc}}"
        spec.body.mode = .raw; spec.body.raw = #"{"note":"{{note}}"}"#
        let post = """
        pm.test('data', () => pm.expect(pm.iterationData.get('card')).to.eql(pm.variables.get('card')));
        pm.test('info', () => pm.expect(pm.info.iterationCount).to.eql(3));
        pm.test('obj', () => pm.expect(Object.keys(pm.iterationData.toObject()).sort()).to.eql(['amount','card','note','who']));
        pm.test('has', () => pm.expect(pm.iterationData.has('note') && !pm.iterationData.has('zzz')).to.be.true);
        pm.test('replaceIn', () => pm.expect(pm.variables.replaceIn('{{card}}')).to.eql(pm.iterationData.get('card')));
        """
        let pre = "pm.variables.set('loc', 'local-' + pm.info.iteration);"
        let coll = RequestCollection(name: "Pay", variables: [KV("who", "collection"), KV("amount", "coll-amount")],
                                     items: [.request(SavedRequest(name: "Pay", spec: spec, scripts: Scripts(pre: pre, post: post)))])
        let env = RequestEnvironment(name: "Dev", values: [EnvVariable("who", "environment")])
        let dataCSV = "card,amount,note,who\n4111,100,first,data-1\n5500,250,second,data-2\n6011,7,third,data-3\n"
        let dataRows = (try? RunData.parse(Data(dataCSV.utf8), fileName: "d.csv")) ?? []
        let plan = RunPlan(collection: coll, iterations: 3, environment: env, data: dataRows)
        let results = ResultsBox()
        _ = waitFor { await CollectionRunner(transport: mock).run(plan) { results.add($0) } }
        let urls = seen.requests.map { $0.url?.absoluteString ?? "" }
        check(urls == ["https://pay.test/4111?amount=100&env=data-1&local=local-0", "https://pay.test/5500?amount=250&env=data-2&local=local-1",
                       "https://pay.test/6011?amount=7&env=data-3&local=local-2"], "data: each iteration uses its row; data beats environment and collection: \(urls)")
        check(seen.requests.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) } == [#"{"note":"first"}"#, #"{"note":"second"}"#, #"{"note":"third"}"#], "data: rows fill the body too")
        let fails = results.all.flatMap { $0.execution.tests.filter { !$0.passed }.map { "\($0.name): \($0.error ?? "")" } }
        check(results.all.count == 3 && results.all.allSatisfy { $0.execution.tests.count == 5 } && fails.isEmpty, "data: pm.iterationData in scripts: \(fails)")
        // More iterations than rows: the last row repeats; no data → empty iterationData
        let more = RunPlan(collection: coll, iterations: 5, environment: env, data: dataRows)
        check(more.row(4)?.values["card"] == "6011" && more.row(0)?.values["card"] == "4111" && RunPlan(collection: coll).row(0) == nil, "data: rows beyond the file reuse the last")
        var plainSpec = RequestSpec(); plainSpec.url = "https://pay.test/x"
        let empty = waitFor { await RequestRunner(store: VariableStore(), transport: mock).run(.init(spec: plainSpec, scripts: [Scripts(post: "pm.test('empty', () => pm.expect(pm.iterationData.toObject()).to.eql({}));")])) }
        check(empty?.tests.first?.passed == true, "data: outside a data run pm.iterationData is empty")
        // JSON data keeps number types in scripts
        let typed = RunPlan(collection: RequestCollection(name: "T", items: [.request(SavedRequest(name: "t", spec: plainSpec, scripts: Scripts(post: "pm.test('typed', () => pm.expect(pm.iterationData.get('age')).to.eql(31));")))]), data: jr)
        let tr = ResultsBox()
        _ = waitFor { await CollectionRunner(transport: mock).run(typed) { tr.add($0) } }
        check(tr.all.first?.execution.tests.first?.passed == true, "data: JSON numbers stay numbers in pm.iterationData")
    }
}

final class ResultsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [RunResult] = []
    func add(_ r: RunResult) { lock.withLock { list.append(r) } }
    var all: [RunResult] { lock.withLock { list } }
}

import CryptoKit
enum SymmetricKeyForTests { static func make() -> SymmetricKey { SymmetricKey(size: .bits256) } }
