import Foundation

/// Postman v2.1 keeps examples in an item's `response` array.
extension PM {
    static func examples(_ any: Any?, fallback: RequestSpec) -> [ResponseExample] {
        (any as? [Any] ?? []).compactMap { example($0, fallback: fallback) }
    }

    static func example(_ any: Any, fallback: RequestSpec) -> ResponseExample? {
        guard let o = any as? [String: Any] else { return nil }
        var req = ResponseExample.Request(spec: fallback)
        if let orig = o["originalRequest"] {
            if let u = orig as? String { req.url = u }
            else if let r = orig as? [String: Any] {
                if let m = r["method"] as? String { req.method = m.uppercased() }
                if let u = r["url"] as? String { req.url = u } else if let u = r["url"] as? [String: Any] { req.url = text(u["raw"]) }
                if let hs = r["header"] as? [[String: Any]] {
                    req.headers = hs.filter { !(($0["disabled"] as? Bool) ?? false) }.map { Header(text($0["key"]), text($0["value"])) }
                }
                if let b = r["body"] as? [String: Any] {
                    switch b["mode"] as? String {
                    case "raw": req.body = text(b["raw"])
                    case "graphql": req.body = text((b["graphql"] as? [String: Any])?["query"])
                    default: req.body = nil
                    }
                }
            }
        }
        let code = (o["code"] as? Int) ?? Int(text(o["code"])) ?? 200
        let headers: [Header]
        if let hs = o["header"] as? [[String: Any]] {
            headers = hs.map { Header(text($0["key"]), text($0["value"])) }
        } else { headers = [] }
        let body = text(o["body"])
        let data: Data
        if (o["_postix_base64"] as? Bool) == true, let d = Data(base64Encoded: body) { data = d } else { data = Data(body.utf8) }
        var e = ResponseExample(name: (o["name"] as? String) ?? "\(code)", request: req, status: code, headers: headers, body: data)
        if let s = o["id"] as? String, let id = UUID(uuidString: s) { e.id = id }
        if (o["_postix_truncated"] as? Bool) == true { e.truncated = true }
        return e
    }

    static func export(example e: ResponseExample) -> [String: Any] {
        var orig: [String: Any] = ["method": e.request.method, "url": e.request.url,
                                   "header": e.request.headers.map { ["key": $0.name, "value": $0.value] }]
        if let b = e.request.body { orig["body"] = ["mode": "raw", "raw": b] }
        var o: [String: Any] = [
            "id": e.id.uuidString.lowercased(),
            "name": e.name,
            "originalRequest": orig,
            "status": HTTPURLResponse.localizedString(forStatusCode: e.status).capitalized,
            "code": e.status,
            "header": e.headers.map { ["key": $0.name, "value": $0.value] },
            "body": e.body,
            "_postman_previewlanguage": previewLanguage(e.header("Content-Type") ?? ""),
        ]
        if e.binary { o["_postix_base64"] = true }
        if e.truncated { o["_postix_truncated"] = true }
        return o
    }

    private static func previewLanguage(_ contentType: String) -> String {
        let t = contentType.lowercased()
        if t.contains("json") { return "json" }
        if t.contains("xml") { return "xml" }
        if t.contains("html") { return "html" }
        return "text"
    }
}
