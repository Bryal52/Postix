import Foundation

/// "Code": the request as code for another language, like Postman's code snippets.
public enum SnippetLanguage: String, CaseIterable, Identifiable, Sendable {
    case curl, http, javaOkHttp, javaHttpClient, javaRestAssured, pythonRequests, jsFetch, nodeAxios, go, csharp, swift

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .curl: return "cURL"
        case .http: return "HTTP"
        case .javaOkHttp: return "Java · OkHttp"
        case .javaHttpClient: return "Java · HttpClient"
        case .javaRestAssured: return "Java · RestAssured"
        case .pythonRequests: return "Python · requests"
        case .jsFetch: return "JavaScript · fetch"
        case .nodeAxios: return "Node.js · axios"
        case .go: return "Go · net/http"
        case .csharp: return "C# · HttpClient"
        case .swift: return "Swift · URLSession"
        }
    }
    /// For the editor's highlighting.
    public var highlight: CodeLanguage {
        switch self {
        case .curl: return .shell
        case .http, .pythonRequests: return .plain
        default: return .javascript
        }
    }
}

/// The request as every language sees it: final URL, headers with auth, one kind of body.
public struct CodeRequest: Equatable, Sendable {
    public enum Body: Equatable, Sendable {
        case none
        case text(String)
        case urlencoded([Pair])
        case form([FormPart])
        case file(String)
    }
    public struct Pair: Equatable, Sendable {
        public var key, value: String
        public init(key: String, value: String) { self.key = key; self.value = value }
    }
    public struct FormPart: Equatable, Sendable {
        public var key, value: String; public var isFile: Bool
        public init(key: String, value: String, isFile: Bool) { self.key = key; self.value = value; self.isFile = isFile }
    }

    public var method: String
    public var url: String
    public var headers: [Pair]
    public var body: Body
    /// Auth this snippet can't do by itself (Digest, AWS): said in a comment.
    public var note: String?

    /// Percent-encodes what a URL can't hold as typed (spaces, Cyrillic, quotes), the way Send does;
    /// keeps `%XX` escapes and `{{variables}}` as they are, so every snippet gets a URL its library accepts.
    public static func encodeURL(_ s: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%{}")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// `fill` fills {{variables}} (identity keeps them); `oauthToken` is the current OAuth 2.0 token, if any.
    public init(_ spec: RequestSpec, fill: (String) -> String = { $0 }, oauthToken: String? = nil) {
        method = spec.method.uppercased()
        url = CodeRequest.encodeURL(fill(spec.url).trimmingCharacters(in: .whitespacesAndNewlines))
        var hs = spec.headers.filter { $0.enabled && !$0.key.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { Pair(key: fill($0.key).trimmingCharacters(in: .whitespaces), value: fill($0.value)) }
            .filter { !["content-length", "accept-encoding"].contains($0.key.lowercased()) }
        func has(_ n: String) -> Bool { hs.contains { $0.key.caseInsensitiveCompare(n) == .orderedSame } }
        let a = spec.auth
        switch a.type {
        case .none: break
        case .bearer: if !has("Authorization") { hs.append(Pair(key: "Authorization", value: "Bearer \(fill(a.token))")) }
        case .basic:
            if !has("Authorization") {
                hs.append(Pair(key: "Authorization", value: "Basic " + Data("\(fill(a.username)):\(fill(a.password))".utf8).base64EncodedString()))
            }
        case .apiKey:
            let k = fill(a.apiKey).trimmingCharacters(in: .whitespaces)
            if !k.isEmpty {
                if a.apiInHeader { if !has(k) { hs.append(Pair(key: k, value: fill(a.apiValue))) } }
                else { url += (url.contains("?") ? "&" : "?") + "\(k)=\(RequestSpec.formEncode(fill(a.apiValue)))" }
            }
        case .oauth2:
            if !has("Authorization") {
                let prefix = fill(a.oauthHeaderPrefix).trimmingCharacters(in: .whitespaces)
                let t = oauthToken ?? "<OAuth 2.0 access token>"
                hs.append(Pair(key: "Authorization", value: prefix.isEmpty ? t : "\(prefix) \(t)"))
            }
        case .digest: note = "Digest Auth: add it with your HTTP client's digest support (user \(fill(a.username)))."
        case .awsV4: note = "AWS Signature v4 (\(fill(a.awsRegion)), \(fill(a.awsService))): sign the request with the AWS SDK."
        case .jwt:
            // Signed now when every value is filled in; otherwise a placeholder.
            let token = (try? JWT.token(for: a, fill: fill)).flatMap { t in [a.jwtSecret, a.jwtPrivateKey, a.jwtPayload].contains { fill($0).contains("{{") } ? nil : t }
            if a.jwtInHeader {
                if !has("Authorization") {
                    let prefix = fill(a.jwtHeaderPrefix).trimmingCharacters(in: .whitespaces)
                    let t = token ?? "<JWT signed with \(a.jwtAlgorithm.rawValue)>"
                    hs.append(Pair(key: "Authorization", value: prefix.isEmpty ? t : "\(prefix) \(t)"))
                }
            } else {
                let k = fill(a.jwtQueryKey).trimmingCharacters(in: .whitespaces)
                if !k.isEmpty { url += (url.contains("?") ? "&" : "?") + "\(k)=\(token ?? "<JWT>")" }
            }
            if token == nil { note = "JWT Bearer (\(a.jwtAlgorithm.rawValue)): sign the token in your code; it was not made here because some values are still {{variables}}." }
        case .ntlm:
            let d = fill(a.ntlmDomain).trimmingCharacters(in: .whitespaces)
            note = "NTLM: use your HTTP client's NTLM support (user \(d.isEmpty ? "" : d + "\\")\(fill(a.username)))."
        }
        let b = spec.body
        switch b.mode {
        case .none: body = .none
        case .raw:
            body = .text(fill(b.raw))
            if !has("Content-Type") { hs.append(Pair(key: "Content-Type", value: b.language.contentType)) }
        case .graphql:
            let vars = fill(b.graphqlVariables).trimmingCharacters(in: .whitespacesAndNewlines)
            body = .text("{\"query\":\(RequestSpec.jsonString(fill(b.graphqlQuery))),\"variables\":\(vars.isEmpty ? "{}" : vars)}")
            if !has("Content-Type") { hs.append(Pair(key: "Content-Type", value: "application/json")) }
        case .urlencoded:
            body = .urlencoded(b.urlencoded.filter { $0.enabled && !$0.key.isEmpty }.map { Pair(key: fill($0.key), value: fill($0.value)) })
            if !has("Content-Type") { hs.append(Pair(key: "Content-Type", value: "application/x-www-form-urlencoded")) }
        case .formData:
            body = .form(b.form.filter { $0.enabled && !$0.key.isEmpty }.map { FormPart(key: fill($0.key), value: fill($0.value), isFile: $0.isFile) })
            hs.removeAll { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }   // the library sets the boundary
        case .binary:
            let p = fill(b.binaryPath)
            body = p.isEmpty ? .none : .file(p)
        }
        headers = hs
    }

    var contentType: String? { headers.first { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }?.value }
    var urlencodedText: String {
        guard case .urlencoded(let ps) = body else { return "" }
        return ps.map { "\(RequestSpec.formEncode($0.key))=\(RequestSpec.formEncode($0.value))" }.joined(separator: "&")
    }
}

public enum CodeGen {
    public static func code(_ r: CodeRequest, _ lang: SnippetLanguage) -> String {
        var out: String
        switch lang {
        case .curl: out = curl(r)
        case .http: out = http(r)
        case .javaOkHttp: out = okhttp(r)
        case .javaHttpClient: out = javaHttpClient(r)
        case .javaRestAssured: out = restAssured(r)
        case .pythonRequests: out = python(r)
        case .jsFetch: out = fetch(r)
        case .nodeAxios: out = axios(r)
        case .go: out = go(r)
        case .csharp: out = csharp(r)
        case .swift: out = swift(r)
        }
        if let n = r.note {
            let c = lang == .pythonRequests || lang == .curl || lang == .http ? "# " : "// "
            out = c + n + "\n" + out
        }
        return out
    }

    /// A double-quoted string literal (Java, JS, Go, C#, Swift, Python).
    static func q(_ s: String) -> String {
        var o = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\\": o += "\\\\"
            case "\"": o += "\\\""
            case "\n": o += "\\n"
            case "\r": o += "\\r"
            case "\t": o += "\\t"
            default: o.unicodeScalars.append(ch)
            }
        }
        return o + "\""
    }
    static func sh(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    static func fileName(_ p: String) -> String { (p as NSString).lastPathComponent }
    static var hasBodyMethods: Set<String> { ["POST", "PUT", "PATCH", "DELETE"] }

    static func curl(_ r: CodeRequest) -> String {
        var l = ["curl --location " + (r.method == "GET" ? "" : "--request \(CurlTemplate.isToken(r.method) ? r.method : sh(r.method)) ") + (r.url.hasPrefix("-") ? "--url " : "") + sh(r.url)]
        for h in r.headers { l.append("--header " + sh("\(h.key): \(h.value)")) }
        switch r.body {
        case .none: break
        case .text(let t): l.append("--data-raw " + sh(t))
        case .urlencoded(let ps): for p in ps { l.append("--data-urlencode " + sh("\(p.key)=\(p.value)")) }
        case .form(let ps): for p in ps { l.append(p.isFile ? "--form " + sh("\(p.key)=@\"\(p.value)\"") : "--form-string " + sh("\(p.key)=\(p.value)")) }
        case .file(let p): l.append("--data-binary " + sh("@" + p))
        }
        return l.joined(separator: " \\\n  ")
    }

    static func http(_ r: CodeRequest) -> String {
        let u = URLComponents(string: r.url)
        let path = (u?.percentEncodedPath).flatMap { $0.isEmpty ? nil : $0 } ?? "/"
        var l = ["\(r.method) \(path)\(u?.percentEncodedQuery.map { "?" + $0 } ?? "") HTTP/1.1", "Host: \(u?.host ?? r.url)\(u?.port.map { ":\($0)" } ?? "")"]
        l += r.headers.map { "\($0.key): \($0.value)" }
        switch r.body {
        case .none: return l.joined(separator: "\n")
        case .text(let t): return (l + ["Content-Length: \(t.utf8.count)", "", t]).joined(separator: "\n")
        case .urlencoded: return (l + ["Content-Length: \(r.urlencodedText.utf8.count)", "", r.urlencodedText]).joined(separator: "\n")
        case .file(let p): return (l + ["", "<contents of \(p)>"]).joined(separator: "\n")
        case .form(let ps):
            l.append("Content-Type: multipart/form-data; boundary=----PostixBoundary")
            l.append("")
            for p in ps {
                l.append("------PostixBoundary")
                if p.isFile {
                    l += ["Content-Disposition: form-data; name=\"\(p.key)\"; filename=\"\(fileName(p.value))\"", "Content-Type: application/octet-stream", "", "<contents of \(p.value)>"]
                } else { l += ["Content-Disposition: form-data; name=\"\(p.key)\"", "", p.value] }
            }
            l.append("------PostixBoundary--")
            return l.joined(separator: "\n")
        }
    }

    static func okhttp(_ r: CodeRequest) -> String {
        var l = ["OkHttpClient client = new OkHttpClient().newBuilder().build();"]
        var bodyVar = "null"
        switch r.body {
        case .none:
            if hasBodyMethods.contains(r.method) && r.method != "DELETE" { l.append("RequestBody body = RequestBody.create(new byte[0], null);"); bodyVar = "body" }
        case .text(let t):
            l.append("MediaType mediaType = MediaType.parse(\(q(r.contentType ?? "text/plain")));")
            l.append("RequestBody body = RequestBody.create(\(q(t)), mediaType);"); bodyVar = "body"
        case .urlencoded(let ps):
            l.append("RequestBody body = new FormBody.Builder()")
            l += ps.map { "    .add(\(q($0.key)), \(q($0.value)))" }
            l.append("    .build();"); bodyVar = "body"
        case .form(let ps):
            l.append("RequestBody body = new MultipartBody.Builder().setType(MultipartBody.FORM)")
            l += ps.map { $0.isFile
                ? "    .addFormDataPart(\(q($0.key)), \(q(fileName($0.value))), RequestBody.create(new File(\(q($0.value))), MediaType.parse(\"application/octet-stream\")))"
                : "    .addFormDataPart(\(q($0.key)), \(q($0.value)))" }
            l.append("    .build();"); bodyVar = "body"
        case .file(let p):
            l.append("RequestBody body = RequestBody.create(new File(\(q(p))), MediaType.parse(\(q(r.contentType ?? "application/octet-stream"))));"); bodyVar = "body"
        }
        l.append("Request request = new Request.Builder()")
        l.append("    .url(\(q(r.url)))")
        l.append("    .method(\(q(r.method)), \(bodyVar))")
        l += r.headers.map { "    .addHeader(\(q($0.key)), \(q($0.value)))" }
        l.append("    .build();")
        l.append("Response response = client.newCall(request).execute();")
        l.append("System.out.println(response.body().string());")
        return l.joined(separator: "\n")
    }

    static func javaHttpClient(_ r: CodeRequest) -> String {
        var l: [String] = []
        let publisher: String
        switch r.body {
        case .none: publisher = "HttpRequest.BodyPublishers.noBody()"
        case .text(let t): publisher = "HttpRequest.BodyPublishers.ofString(\(q(t)))"
        case .urlencoded: publisher = "HttpRequest.BodyPublishers.ofString(\(q(r.urlencodedText)))"
        case .file(let p): publisher = "HttpRequest.BodyPublishers.ofFile(Path.of(\(q(p))))"
        case .form:
            l.append("// form-data: java.net.http has no multipart builder. Build the body yourself, or use the OkHttp snippet.")
            publisher = "HttpRequest.BodyPublishers.noBody()"
        }
        l.append("HttpClient client = HttpClient.newHttpClient();")
        l.append("HttpRequest request = HttpRequest.newBuilder()")
        l.append("    .uri(URI.create(\(q(r.url))))")
        l += r.headers.filter { $0.key.lowercased() != "host" }.map { "    .header(\(q($0.key)), \(q($0.value)))" }
        l.append("    .method(\(q(r.method)), \(publisher))")
        l.append("    .build();")
        l.append("HttpResponse<String> response = client.send(request, HttpResponse.BodyHandlers.ofString());")
        l.append("System.out.println(response.body());")
        return l.joined(separator: "\n")
    }

    static func restAssured(_ r: CodeRequest) -> String {
        var l = ["Response response = RestAssured.given()"]
        l += r.headers.map { "    .header(\(q($0.key)), \(q($0.value)))" }
        switch r.body {
        case .none: break
        case .text(let t): l.append("    .body(\(q(t)))")
        case .urlencoded(let ps): l += ps.map { "    .formParam(\(q($0.key)), \(q($0.value)))" }
        case .form(let ps): l += ps.map { $0.isFile ? "    .multiPart(\(q($0.key)), new File(\(q($0.value))))" : "    .multiPart(\(q($0.key)), \(q($0.value)))" }
        case .file(let p): l.append("    .body(new File(\(q(p))))")
        }
        l.append("    .when()")
        l.append("    .request(\(q(r.method)), \(q(r.url)));")
        l.append("System.out.println(response.asString());")
        return l.joined(separator: "\n")
    }

    static func python(_ r: CodeRequest) -> String {
        var l = ["import requests", "", "url = \(q(r.url))"]
        var args = ["url"]
        if !r.headers.isEmpty {
            l.append("headers = {")
            l += r.headers.map { "    \(q($0.key)): \(q($0.value))," }
            l.append("}")
            args.append("headers=headers")
        }
        switch r.body {
        case .none: break
        case .text(let t): l.append("payload = \(q(t))"); args.append("data=payload.encode(\"utf-8\")")
        case .urlencoded(let ps):
            l.append("payload = {"); l += ps.map { "    \(q($0.key)): \(q($0.value))," }; l.append("}"); args.append("data=payload")
        case .form(let ps):
            let text = ps.filter { !$0.isFile }, files = ps.filter(\.isFile)
            if !text.isEmpty { l.append("payload = {"); l += text.map { "    \(q($0.key)): \(q($0.value))," }; l.append("}"); args.append("data=payload") }
            if !files.isEmpty {
                l.append("files = ["); l += files.map { "    (\(q($0.key)), (\(q(fileName($0.value))), open(\(q($0.value)), \"rb\"), \"application/octet-stream\"))," }; l.append("]")
                args.append("files=files")
            }
        case .file(let p): l.append("payload = open(\(q(p)), \"rb\")"); args.append("data=payload")
        }
        l += ["", "response = requests.request(\(q(r.method)), \(args.joined(separator: ", ")))", "print(response.text)"]
        return l.joined(separator: "\n")
    }

    static func fetch(_ r: CodeRequest) -> String {
        var l = ["const headers = new Headers();"]
        l += r.headers.map { "headers.append(\(q($0.key)), \(q($0.value)));" }
        var opts = ["method: \(q(r.method))", "headers"]
        switch r.body {
        case .none: break
        case .text(let t): l += ["", "const body = \(q(t));"]; opts.append("body")
        case .urlencoded(let ps):
            l += ["", "const body = new URLSearchParams();"] + ps.map { "body.append(\(q($0.key)), \(q($0.value)));" }; opts.append("body")
        case .form(let ps):
            l += ["", "const body = new FormData();"] + ps.map { $0.isFile
                ? "body.append(\(q($0.key)), fileInput.files[0], \(q(fileName($0.value))));   // \($0.value)"
                : "body.append(\(q($0.key)), \(q($0.value)));" }
            opts.append("body")
        case .file(let p): l += ["", "const body = fileInput.files[0];   // \(p)"]; opts.append("body")
        }
        opts.append("redirect: \"follow\"")
        l += ["", "const response = await fetch(\(q(r.url)), { \(opts.joined(separator: ", ")) });", "console.log(await response.text());"]
        return l.joined(separator: "\n")
    }

    static func axios(_ r: CodeRequest) -> String {
        var l = ["const axios = require(\"axios\");"]
        var headerExtra = ""
        var hasData = true
        switch r.body {
        case .none: hasData = false
        case .text(let t): l.append("const data = \(q(t));")
        case .urlencoded(let ps):
            l.append("const data = new URLSearchParams({"); l += ps.map { "  \(q($0.key)): \(q($0.value))," }; l.append("}).toString();")
        case .form(let ps):
            l.insert("const FormData = require(\"form-data\");", at: 1)
            if ps.contains(where: \.isFile) { l.insert("const fs = require(\"fs\");", at: 2) }
            l.append("const data = new FormData();")
            l += ps.map { $0.isFile ? "data.append(\(q($0.key)), fs.createReadStream(\(q($0.value))));" : "data.append(\(q($0.key)), \(q($0.value)));" }
            headerExtra = "    ...data.getHeaders(),"
        case .file(let p):
            l.insert("const fs = require(\"fs\");", at: 1)
            l.append("const data = fs.createReadStream(\(q(p)));")
        }
        l += ["", "const config = {", "  method: \(q(r.method.lowercased())),", "  maxBodyLength: Infinity,", "  url: \(q(r.url)),", "  headers: {"]
        l += r.headers.map { "    \(q($0.key)): \(q($0.value))," }
        if !headerExtra.isEmpty { l.append(headerExtra) }
        l.append("  },")
        if hasData { l.append("  data,") }
        l += ["};", "", "axios.request(config)", "  .then((response) => console.log(JSON.stringify(response.data)))", "  .catch((error) => console.log(error));"]
        return l.joined(separator: "\n")
    }

    static func go(_ r: CodeRequest) -> String {
        var imports: Set<String> = ["fmt", "io", "net/http"]
        var pre: [String] = []
        var payload = "nil"
        var after: [String] = []
        switch r.body {
        case .none: break
        case .text(let t): imports.insert("strings"); pre.append("\tpayload := strings.NewReader(\(q(t)))"); payload = "payload"
        case .urlencoded: imports.insert("strings"); pre.append("\tpayload := strings.NewReader(\(q(r.urlencodedText)))"); payload = "payload"
        case .file(let p):
            imports.insert("os")
            pre += ["\tpayload, err := os.Open(\(q(p)))", "\tif err != nil {", "\t\tpanic(err)", "\t}", "\tdefer payload.Close()"]; payload = "payload"
        case .form(let ps):
            imports.formUnion(["bytes", "mime/multipart"])
            pre += ["\tpayload := &bytes.Buffer{}", "\twriter := multipart.NewWriter(payload)"]
            for (i, p) in ps.enumerated() {
                if p.isFile {
                    imports.formUnion(["os", "path/filepath"])
                    pre += ["\tfile\(i), err := os.Open(\(q(p.value)))", "\tif err != nil {", "\t\tpanic(err)", "\t}", "\tdefer file\(i).Close()",
                            "\tpart\(i), _ := writer.CreateFormFile(\(q(p.key)), filepath.Base(\(q(p.value))))", "\tio.Copy(part\(i), file\(i))"]
                } else { pre.append("\t_ = writer.WriteField(\(q(p.key)), \(q(p.value)))") }
            }
            pre.append("\twriter.Close()")
            payload = "payload"
            after.append("\treq.Header.Set(\"Content-Type\", writer.FormDataContentType())")
        }
        var l = ["package main", "", "import ("] + imports.sorted().map { "\t\(q($0))" } + [")", "", "func main() {"]
        l += pre
        l += ["\treq, err := http.NewRequest(\(q(r.method)), \(q(r.url)), \(payload))", "\tif err != nil {", "\t\tpanic(err)", "\t}"]
        l += r.headers.map { "\treq.Header.Add(\(q($0.key)), \(q($0.value)))" }
        l += after
        l += ["\tres, err := http.DefaultClient.Do(req)", "\tif err != nil {", "\t\tpanic(err)", "\t}", "\tdefer res.Body.Close()",
              "\tbody, _ := io.ReadAll(res.Body)", "\tfmt.Println(string(body))", "}"]
        return l.joined(separator: "\n")
    }

    static func csharp(_ r: CodeRequest) -> String {
        var l = ["using System.Net.Http.Headers;", "", "using var client = new HttpClient();",
                 "var request = new HttpRequestMessage(new HttpMethod(\(q(r.method))), \(q(r.url)));"]
        let ct = r.contentType
        l += r.headers.filter { $0.key.caseInsensitiveCompare("Content-Type") != .orderedSame }
            .map { "request.Headers.TryAddWithoutValidation(\(q($0.key)), \(q($0.value)));" }
        switch r.body {
        case .none: break
        case .text(let t): l.append("request.Content = new StringContent(\(q(t)));")
        case .urlencoded(let ps):
            l.append("request.Content = new FormUrlEncodedContent(new[]")
            l.append("{"); l += ps.map { "    new KeyValuePair<string, string>(\(q($0.key)), \(q($0.value)))," }; l.append("});")
        case .form(let ps):
            l.append("var content = new MultipartFormDataContent();")
            l += ps.map { $0.isFile
                ? "content.Add(new StreamContent(File.OpenRead(\(q($0.value)))), \(q($0.key)), \(q(fileName($0.value))));"
                : "content.Add(new StringContent(\(q($0.value))), \(q($0.key)));" }
            l.append("request.Content = content;")
        case .file(let p): l.append("request.Content = new StreamContent(File.OpenRead(\(q(p))));")
        }
        if let ct, ![CodeRequest.Body.none].contains(r.body), !(r.body.isForm) {
            l.append("request.Content.Headers.ContentType = MediaTypeHeaderValue.Parse(\(q(ct)));")
        }
        l += ["var response = await client.SendAsync(request);", "Console.WriteLine(await response.Content.ReadAsStringAsync());"]
        return l.joined(separator: "\n")
    }

    static func swift(_ r: CodeRequest) -> String {
        var l = ["import Foundation", "", "var request = URLRequest(url: URL(string: \(q(r.url)))!)", "request.httpMethod = \(q(r.method))"]
        l += r.headers.map { "request.addValue(\(q($0.value)), forHTTPHeaderField: \(q($0.key)))" }
        switch r.body {
        case .none: break
        case .text(let t): l.append("request.httpBody = Data(\(q(t)).utf8)")
        case .urlencoded: l.append("request.httpBody = Data(\(q(r.urlencodedText)).utf8)")
        case .file(let p): l.append("request.httpBody = try Data(contentsOf: URL(fileURLWithPath: \(q(p))))")
        case .form(let ps):
            l += [#"let boundary = "Boundary-\(UUID().uuidString)""#, "var body = Data()"]
            for p in ps {
                if p.isFile {
                    l.append(#"body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\""# + esc(p.key) + #"\"; filename=\""# + esc(fileName(p.value)) + #"\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))"#)
                    l.append("body.append(try Data(contentsOf: URL(fileURLWithPath: \(q(p.value)))))")
                    l.append(#"body.append(Data("\r\n".utf8))"#)
                } else {
                    l.append(#"body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\""# + esc(p.key) + #"\"\r\n\r\n".utf8))"#)
                    l.append("body.append(Data(\(q(p.value)).utf8))")
                    l.append(#"body.append(Data("\r\n".utf8))"#)
                }
            }
            l.append(#"body.append(Data("--\(boundary)--\r\n".utf8))"#)
            l.append(#"request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")"#)
            l.append("request.httpBody = body")
        }
        l += ["", "let (data, _) = try await URLSession.shared.data(for: request)", "print(String(decoding: data, as: UTF8.self))"]
        return l.joined(separator: "\n")
    }

    /// Inside an existing Swift string literal: escaped quotes and backslashes, no surrounding quotes.
    static func esc(_ s: String) -> String { String(q(s).dropFirst().dropLast()) }
}

extension CodeRequest.Body {
    var isForm: Bool { if case .form = self { return true }; return false }
}
