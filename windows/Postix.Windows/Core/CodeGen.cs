using System.Text;

namespace Postix.Core;

/// "Code": the request as code for another language (the same snippets as on the Mac).
public enum SnippetLanguage { curl, http, javaOkHttp, javaHttpClient, javaRestAssured, pythonRequests, jsFetch, nodeAxios, go, csharp, swift }

public sealed class CodeRequest
{
    public enum Kind { None, Text, Urlencoded, Form, File }
    public sealed record Pair(string Key, string Value);
    public sealed record Part(string Key, string Value, bool IsFile);

    public string Method = "GET";
    public string Url = "";
    public List<Pair> Headers = new();
    public Kind BodyKind;
    public string Text = "";
    public List<Pair> Fields = new();
    public List<Part> Parts = new();
    public string FilePath = "";
    public string? Note;

    public static string Title(SnippetLanguage l) => l switch
    {
        SnippetLanguage.curl => "cURL", SnippetLanguage.http => "HTTP", SnippetLanguage.javaOkHttp => "Java · OkHttp", SnippetLanguage.javaHttpClient => "Java · HttpClient",
        SnippetLanguage.javaRestAssured => "Java · RestAssured", SnippetLanguage.pythonRequests => "Python · requests", SnippetLanguage.jsFetch => "JavaScript · fetch",
        SnippetLanguage.nodeAxios => "Node.js · axios", SnippetLanguage.go => "Go · net/http", SnippetLanguage.csharp => "C# · HttpClient", _ => "Swift · URLSession",
    };

    static string FormEncode(string s) => Uri.EscapeDataString(s).Replace("%7B", "{").Replace("%7D", "}");

    public CodeRequest(RequestSpec spec, Func<string, string>? fill = null, string? oauthToken = null)
    {
        fill ??= s => s;
        Method = spec.Method.Trim().ToUpperInvariant();
        Url = EncodeUrl(fill(spec.Url).Trim());
        var hs = spec.Headers.Where(h => h.Enabled && h.Key.Trim().Length > 0).Select(h => new Pair(fill(h.Key).Trim(), fill(h.Value)))
            .Where(h => !h.Key.Equals("content-length", StringComparison.OrdinalIgnoreCase) && !h.Key.Equals("accept-encoding", StringComparison.OrdinalIgnoreCase)).ToList();
        bool Has(string n) => hs.Any(h => h.Key.Equals(n, StringComparison.OrdinalIgnoreCase));
        var a = spec.Auth;
        switch (a.Type)
        {
            case AuthType.bearer when !Has("Authorization"): hs.Add(new("Authorization", "Bearer " + fill(a.Token))); break;
            case AuthType.basic when !Has("Authorization"): hs.Add(new("Authorization", "Basic " + Convert.ToBase64String(Encoding.UTF8.GetBytes(fill(a.Username) + ":" + fill(a.Password))))); break;
            case AuthType.apikey:
                var k = fill(a.ApiKey).Trim();
                if (k.Length > 0)
                {
                    if (a.ApiInHeader) { if (!Has(k)) hs.Add(new(k, fill(a.ApiValue))); }
                    else Url += (Url.Contains('?') ? "&" : "?") + k + "=" + FormEncode(fill(a.ApiValue));
                }
                break;
            case AuthType.oauth2 when !Has("Authorization"):
                var prefix = fill(a.OAuthHeaderPrefix).Trim();
                var t = oauthToken ?? "<OAuth 2.0 access token>";
                hs.Add(new("Authorization", prefix.Length == 0 ? t : prefix + " " + t)); break;
            case AuthType.digest: Note = $"Digest Auth: add it with your HTTP client's digest support (user {fill(a.Username)})."; break;
            case AuthType.ntlm:
                var ndom = fill(a.NtlmDomain).Trim();
                Note = "NTLM: use your HTTP client's NTLM/Windows authentication (user " + (ndom.Length > 0 ? ndom + "\\" : "") + fill(a.Username) + ")."; break;
            case AuthType.jwt:
                // Signed here when every value is filled; otherwise a placeholder says where it goes.
                string jwt;
                try { jwt = Placeholders(a) ? "<JWT signed on send>" : Jwt.Token(a, fill); } catch { jwt = "<JWT signed on send>"; }
                if (a.JwtInHeader) { if (!Has("Authorization")) { var px = fill(a.JwtHeaderPrefix).Trim(); hs.Add(new("Authorization", px.Length == 0 ? jwt : px + " " + jwt)); } }
                else Url += (Url.Contains('?') ? "&" : "?") + fill(a.JwtQueryKey) + "=" + (jwt.StartsWith('<') ? jwt : FormEncode(jwt));
                bool Placeholders(Auth x) => new[] { x.JwtSecret, x.JwtPrivateKey, x.JwtPayload, x.JwtHeader }.Any(v => fill(v).Contains("{{"));
                break;
            case AuthType.awsv4: Note = $"AWS Signature v4 ({fill(a.AwsRegion)}, {fill(a.AwsService)}): sign the request with the AWS SDK."; break;
        }
        var b = spec.Body;
        switch (b.Mode)
        {
            case BodyMode.raw:
                BodyKind = Kind.Text; Text = fill(b.Raw);
                if (!Has("Content-Type")) hs.Add(new("Content-Type", Body.ContentType(b.Language)));
                break;
            case BodyMode.graphql:
                BodyKind = Kind.Text; Text = Http.GraphqlBody(fill(b.GraphqlQuery), fill(b.GraphqlVariables));
                if (!Has("Content-Type")) hs.Add(new("Content-Type", "application/json"));
                break;
            case BodyMode.urlencoded:
                BodyKind = Kind.Urlencoded; Fields = b.Urlencoded.Where(f => f.Enabled && f.Key.Length > 0).Select(f => new Pair(fill(f.Key), fill(f.Value))).ToList();
                if (!Has("Content-Type")) hs.Add(new("Content-Type", "application/x-www-form-urlencoded"));
                break;
            case BodyMode.formdata:
                BodyKind = Kind.Form; Parts = b.Form.Where(f => f.Enabled && f.Key.Length > 0).Select(f => new Part(fill(f.Key), fill(f.Value), f.IsFile)).ToList();
                hs.RemoveAll(h => h.Key.Equals("Content-Type", StringComparison.OrdinalIgnoreCase));
                break;
            case BodyMode.binary:
                var p = fill(b.BinaryPath);
                if (p.Length > 0) { BodyKind = Kind.File; FilePath = p; }
                break;
        }
        Headers = hs;
    }

    public string? ContentType => Headers.FirstOrDefault(h => h.Key.Equals("Content-Type", StringComparison.OrdinalIgnoreCase))?.Value;
    const string UrlSafe = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%{}";

    /// Percent-encodes what a URL can't hold as typed (spaces, Cyrillic, quotes), the way Send does;
    /// keeps %XX escapes and {{variables}} as they are, so every snippet gets a URL its library accepts.
    public static string EncodeUrl(string s)
    {
        var sb = new StringBuilder();
        foreach (var rune in s.EnumerateRunes())
        {
            if (rune.IsAscii && UrlSafe.Contains((char)rune.Value)) { sb.Append((char)rune.Value); continue; }
            Span<byte> buf = stackalloc byte[4];
            var n = rune.EncodeToUtf8(buf);
            for (var i = 0; i < n; i++) sb.Append('%').Append(buf[i].ToString("X2"));
        }
        return sb.ToString();
    }

    public string UrlencodedText => string.Join("&", Fields.Select(f => FormEncode(f.Key) + "=" + FormEncode(f.Value)));
}

public static class CodeGen
{
    public static string Code(CodeRequest r, SnippetLanguage lang)
    {
        var o = lang switch
        {
            SnippetLanguage.curl => Curl(r), SnippetLanguage.http => HttpText(r), SnippetLanguage.javaOkHttp => OkHttp(r), SnippetLanguage.javaHttpClient => JavaHttpClient(r),
            SnippetLanguage.javaRestAssured => RestAssured(r), SnippetLanguage.pythonRequests => Python(r), SnippetLanguage.jsFetch => Fetch(r),
            SnippetLanguage.nodeAxios => Axios(r), SnippetLanguage.go => Go(r), SnippetLanguage.csharp => CSharp(r), _ => Swift(r),
        };
        if (r.Note != null) o = (lang is SnippetLanguage.pythonRequests or SnippetLanguage.curl or SnippetLanguage.http ? "# " : "// ") + r.Note + "\n" + o;
        return o;
    }

    /// A double-quoted string literal (Java, JS, Go, C#, Swift, Python).
    public static string Q(string s)
    {
        var sb = new StringBuilder("\"");
        foreach (var ch in s)
            sb.Append(ch switch { '\\' => "\\\\", '"' => "\\\"", '\n' => "\\n", '\r' => "\\r", '\t' => "\\t", _ => ch.ToString() });
        return sb.Append('"').ToString();
    }
    static string Sh(string s) => "'" + s.Replace("'", "'\\''") + "'";
    static string FileName(string p) => p.Replace('\\', '/').Split('/').Last();
    static string Esc(string s) => Q(s)[1..^1];
    static string Join(List<string> l) => string.Join("\n", l);

    static string Curl(CodeRequest r)
    {
        var l = new List<string> { "curl --location " + (r.Method == "GET" ? "" : "--request " + (Http.IsToken(r.Method) ? r.Method : Sh(r.Method)) + " ") + (r.Url.StartsWith('-') ? "--url " : "") + Sh(r.Url) };
        l.AddRange(r.Headers.Select(h => "--header " + Sh($"{h.Key}: {h.Value}")));
        switch (r.BodyKind)
        {
            case CodeRequest.Kind.Text: l.Add("--data-raw " + Sh(r.Text)); break;
            case CodeRequest.Kind.Urlencoded: l.AddRange(r.Fields.Select(f => "--data-urlencode " + Sh($"{f.Key}={f.Value}"))); break;
            case CodeRequest.Kind.Form: l.AddRange(r.Parts.Select(p => p.IsFile ? "--form " + Sh($"{p.Key}=@\"{p.Value}\"") : "--form-string " + Sh($"{p.Key}={p.Value}"))); break;
            case CodeRequest.Kind.File: l.Add("--data-binary " + Sh("@" + r.FilePath)); break;
        }
        return string.Join(" \\\n  ", l);
    }

    static string HttpText(CodeRequest r)
    {
        Uri.TryCreate(r.Url, UriKind.Absolute, out var u);
        var path = u == null ? r.Url : (u.AbsolutePath.Length == 0 ? "/" : u.AbsolutePath) + u.Query;
        var l = new List<string> { $"{r.Method} {path} HTTP/1.1", "Host: " + (u == null ? r.Url : u.IsDefaultPort ? u.Host : $"{u.Host}:{u.Port}") };
        l.AddRange(r.Headers.Select(h => $"{h.Key}: {h.Value}"));
        switch (r.BodyKind)
        {
            case CodeRequest.Kind.Text: l.AddRange([$"Content-Length: {Encoding.UTF8.GetByteCount(r.Text)}", "", r.Text]); break;
            case CodeRequest.Kind.Urlencoded: l.AddRange([$"Content-Length: {Encoding.UTF8.GetByteCount(r.UrlencodedText)}", "", r.UrlencodedText]); break;
            case CodeRequest.Kind.File: l.AddRange(["", $"<contents of {r.FilePath}>"]); break;
            case CodeRequest.Kind.Form:
                l.Add("Content-Type: multipart/form-data; boundary=----PostixBoundary"); l.Add("");
                foreach (var p in r.Parts)
                {
                    l.Add("------PostixBoundary");
                    if (p.IsFile) l.AddRange([$"Content-Disposition: form-data; name=\"{p.Key}\"; filename=\"{FileName(p.Value)}\"", "Content-Type: application/octet-stream", "", $"<contents of {p.Value}>"]);
                    else l.AddRange([$"Content-Disposition: form-data; name=\"{p.Key}\"", "", p.Value]);
                }
                l.Add("------PostixBoundary--");
                break;
        }
        return Join(l);
    }

    static string OkHttp(CodeRequest r)
    {
        var l = new List<string> { "OkHttpClient client = new OkHttpClient().newBuilder().build();" };
        var bodyVar = "null";
        switch (r.BodyKind)
        {
            case CodeRequest.Kind.None:
                if (r.Method is "POST" or "PUT" or "PATCH") { l.Add("RequestBody body = RequestBody.create(new byte[0], null);"); bodyVar = "body"; }
                break;
            case CodeRequest.Kind.Text:
                l.Add($"MediaType mediaType = MediaType.parse({Q(r.ContentType ?? "text/plain")});");
                l.Add($"RequestBody body = RequestBody.create({Q(r.Text)}, mediaType);"); bodyVar = "body"; break;
            case CodeRequest.Kind.Urlencoded:
                l.Add("RequestBody body = new FormBody.Builder()"); l.AddRange(r.Fields.Select(f => $"    .add({Q(f.Key)}, {Q(f.Value)})")); l.Add("    .build();"); bodyVar = "body"; break;
            case CodeRequest.Kind.Form:
                l.Add("RequestBody body = new MultipartBody.Builder().setType(MultipartBody.FORM)");
                l.AddRange(r.Parts.Select(p => p.IsFile
                    ? $"    .addFormDataPart({Q(p.Key)}, {Q(FileName(p.Value))}, RequestBody.create(new File({Q(p.Value)}), MediaType.parse(\"application/octet-stream\")))"
                    : $"    .addFormDataPart({Q(p.Key)}, {Q(p.Value)})"));
                l.Add("    .build();"); bodyVar = "body"; break;
            case CodeRequest.Kind.File:
                l.Add($"RequestBody body = RequestBody.create(new File({Q(r.FilePath)}), MediaType.parse({Q(r.ContentType ?? "application/octet-stream")}));"); bodyVar = "body"; break;
        }
        l.Add("Request request = new Request.Builder()");
        l.Add($"    .url({Q(r.Url)})");
        l.Add($"    .method({Q(r.Method)}, {bodyVar})");
        l.AddRange(r.Headers.Select(h => $"    .addHeader({Q(h.Key)}, {Q(h.Value)})"));
        l.Add("    .build();");
        l.Add("Response response = client.newCall(request).execute();");
        l.Add("System.out.println(response.body().string());");
        return Join(l);
    }

    static string JavaHttpClient(CodeRequest r)
    {
        var l = new List<string>();
        string pub;
        switch (r.BodyKind)
        {
            case CodeRequest.Kind.Text: pub = $"HttpRequest.BodyPublishers.ofString({Q(r.Text)})"; break;
            case CodeRequest.Kind.Urlencoded: pub = $"HttpRequest.BodyPublishers.ofString({Q(r.UrlencodedText)})"; break;
            case CodeRequest.Kind.File: pub = $"HttpRequest.BodyPublishers.ofFile(Path.of({Q(r.FilePath)}))"; break;
            case CodeRequest.Kind.Form:
                l.Add("// form-data: java.net.http has no multipart builder. Build the body yourself, or use the OkHttp snippet.");
                pub = "HttpRequest.BodyPublishers.noBody()"; break;
            default: pub = "HttpRequest.BodyPublishers.noBody()"; break;
        }
        l.Add("HttpClient client = HttpClient.newHttpClient();");
        l.Add("HttpRequest request = HttpRequest.newBuilder()");
        l.Add($"    .uri(URI.create({Q(r.Url)}))");
        l.AddRange(r.Headers.Where(h => !h.Key.Equals("host", StringComparison.OrdinalIgnoreCase)).Select(h => $"    .header({Q(h.Key)}, {Q(h.Value)})"));
        l.Add($"    .method({Q(r.Method)}, {pub})");
        l.Add("    .build();");
        l.Add("HttpResponse<String> response = client.send(request, HttpResponse.BodyHandlers.ofString());");
        l.Add("System.out.println(response.body());");
        return Join(l);
    }

    static string RestAssured(CodeRequest r)
    {
        var l = new List<string> { "Response response = RestAssured.given()" };
        l.AddRange(r.Headers.Select(h => $"    .header({Q(h.Key)}, {Q(h.Value)})"));
        switch (r.BodyKind)
        {
            case CodeRequest.Kind.Text: l.Add($"    .body({Q(r.Text)})"); break;
            case CodeRequest.Kind.Urlencoded: l.AddRange(r.Fields.Select(f => $"    .formParam({Q(f.Key)}, {Q(f.Value)})")); break;
            case CodeRequest.Kind.Form: l.AddRange(r.Parts.Select(p => p.IsFile ? $"    .multiPart({Q(p.Key)}, new File({Q(p.Value)}))" : $"    .multiPart({Q(p.Key)}, {Q(p.Value)})")); break;
            case CodeRequest.Kind.File: l.Add($"    .body(new File({Q(r.FilePath)}))"); break;
        }
        l.Add("    .when()");
        l.Add($"    .request({Q(r.Method)}, {Q(r.Url)});");
        l.Add("System.out.println(response.asString());");
        return Join(l);
    }

    static string Python(CodeRequest r)
    {
        var l = new List<string> { "import requests", "", $"url = {Q(r.Url)}" };
        var args = new List<string> { "url" };
        if (r.Headers.Count > 0) { l.Add("headers = {"); l.AddRange(r.Headers.Select(h => $"    {Q(h.Key)}: {Q(h.Value)},")); l.Add("}"); args.Add("headers=headers"); }
        switch (r.BodyKind)
        {
            case CodeRequest.Kind.Text: l.Add($"payload = {Q(r.Text)}"); args.Add("data=payload.encode(\"utf-8\")"); break;
            case CodeRequest.Kind.Urlencoded: l.Add("payload = {"); l.AddRange(r.Fields.Select(f => $"    {Q(f.Key)}: {Q(f.Value)},")); l.Add("}"); args.Add("data=payload"); break;
            case CodeRequest.Kind.Form:
                var text = r.Parts.Where(p => !p.IsFile).ToList(); var files = r.Parts.Where(p => p.IsFile).ToList();
                if (text.Count > 0) { l.Add("payload = {"); l.AddRange(text.Select(p => $"    {Q(p.Key)}: {Q(p.Value)},")); l.Add("}"); args.Add("data=payload"); }
                if (files.Count > 0)
                {
                    l.Add("files = ["); l.AddRange(files.Select(p => $"    ({Q(p.Key)}, ({Q(FileName(p.Value))}, open({Q(p.Value)}, \"rb\"), \"application/octet-stream\")),")); l.Add("]");
                    args.Add("files=files");
                }
                break;
            case CodeRequest.Kind.File: l.Add($"payload = open({Q(r.FilePath)}, \"rb\")"); args.Add("data=payload"); break;
        }
        l.AddRange(["", $"response = requests.request({Q(r.Method)}, {string.Join(", ", args)})", "print(response.text)"]);
        return Join(l);
    }

    static string Fetch(CodeRequest r)
    {
        var l = new List<string> { "const headers = new Headers();" };
        l.AddRange(r.Headers.Select(h => $"headers.append({Q(h.Key)}, {Q(h.Value)});"));
        var opts = new List<string> { $"method: {Q(r.Method)}", "headers" };
        switch (r.BodyKind)
        {
            case CodeRequest.Kind.Text: l.AddRange(["", $"const body = {Q(r.Text)};"]); opts.Add("body"); break;
            case CodeRequest.Kind.Urlencoded: l.AddRange(["", "const body = new URLSearchParams();"]); l.AddRange(r.Fields.Select(f => $"body.append({Q(f.Key)}, {Q(f.Value)});")); opts.Add("body"); break;
            case CodeRequest.Kind.Form:
                l.AddRange(["", "const body = new FormData();"]);
                l.AddRange(r.Parts.Select(p => p.IsFile ? $"body.append({Q(p.Key)}, fileInput.files[0], {Q(FileName(p.Value))});   // {p.Value}" : $"body.append({Q(p.Key)}, {Q(p.Value)});"));
                opts.Add("body"); break;
            case CodeRequest.Kind.File: l.AddRange(["", $"const body = fileInput.files[0];   // {r.FilePath}"]); opts.Add("body"); break;
        }
        opts.Add("redirect: \"follow\"");
        l.AddRange(["", $"const response = await fetch({Q(r.Url)}, {{ {string.Join(", ", opts)} }});", "console.log(await response.text());"]);
        return Join(l);
    }

    static string Axios(CodeRequest r)
    {
        var l = new List<string> { "const axios = require(\"axios\");" };
        var extra = ""; var hasData = true;
        switch (r.BodyKind)
        {
            case CodeRequest.Kind.None: hasData = false; break;
            case CodeRequest.Kind.Text: l.Add($"const data = {Q(r.Text)};"); break;
            case CodeRequest.Kind.Urlencoded: l.Add("const data = new URLSearchParams({"); l.AddRange(r.Fields.Select(f => $"  {Q(f.Key)}: {Q(f.Value)},")); l.Add("}).toString();"); break;
            case CodeRequest.Kind.Form:
                l.Insert(1, "const FormData = require(\"form-data\");");
                if (r.Parts.Any(p => p.IsFile)) l.Insert(2, "const fs = require(\"fs\");");
                l.Add("const data = new FormData();");
                l.AddRange(r.Parts.Select(p => p.IsFile ? $"data.append({Q(p.Key)}, fs.createReadStream({Q(p.Value)}));" : $"data.append({Q(p.Key)}, {Q(p.Value)});"));
                extra = "    ...data.getHeaders(),"; break;
            case CodeRequest.Kind.File: l.Insert(1, "const fs = require(\"fs\");"); l.Add($"const data = fs.createReadStream({Q(r.FilePath)});"); break;
        }
        l.AddRange(["", "const config = {", $"  method: {Q(r.Method.ToLowerInvariant())},", "  maxBodyLength: Infinity,", $"  url: {Q(r.Url)},", "  headers: {"]);
        l.AddRange(r.Headers.Select(h => $"    {Q(h.Key)}: {Q(h.Value)},"));
        if (extra.Length > 0) l.Add(extra);
        l.Add("  },");
        if (hasData) l.Add("  data,");
        l.AddRange(["};", "", "axios.request(config)", "  .then((response) => console.log(JSON.stringify(response.data)))", "  .catch((error) => console.log(error));"]);
        return Join(l);
    }

    static string Go(CodeRequest r)
    {
        var imports = new SortedSet<string>(StringComparer.Ordinal) { "fmt", "io", "net/http" };
        var pre = new List<string>(); var payload = "nil"; var after = new List<string>();
        switch (r.BodyKind)
        {
            case CodeRequest.Kind.Text: imports.Add("strings"); pre.Add($"\tpayload := strings.NewReader({Q(r.Text)})"); payload = "payload"; break;
            case CodeRequest.Kind.Urlencoded: imports.Add("strings"); pre.Add($"\tpayload := strings.NewReader({Q(r.UrlencodedText)})"); payload = "payload"; break;
            case CodeRequest.Kind.File:
                imports.Add("os"); pre.AddRange([$"\tpayload, err := os.Open({Q(r.FilePath)})", "\tif err != nil {", "\t\tpanic(err)", "\t}", "\tdefer payload.Close()"]); payload = "payload"; break;
            case CodeRequest.Kind.Form:
                imports.Add("bytes"); imports.Add("mime/multipart");
                pre.AddRange(["\tpayload := &bytes.Buffer{}", "\twriter := multipart.NewWriter(payload)"]);
                for (int i = 0; i < r.Parts.Count; i++)
                {
                    var p = r.Parts[i];
                    if (p.IsFile)
                    {
                        imports.Add("os"); imports.Add("path/filepath");
                        pre.AddRange([$"\tfile{i}, err := os.Open({Q(p.Value)})", "\tif err != nil {", "\t\tpanic(err)", "\t}", $"\tdefer file{i}.Close()",
                            $"\tpart{i}, _ := writer.CreateFormFile({Q(p.Key)}, filepath.Base({Q(p.Value)}))", $"\tio.Copy(part{i}, file{i})"]);
                    }
                    else pre.Add($"\t_ = writer.WriteField({Q(p.Key)}, {Q(p.Value)})");
                }
                pre.Add("\twriter.Close()"); payload = "payload";
                after.Add("\treq.Header.Set(\"Content-Type\", writer.FormDataContentType())"); break;
        }
        var l = new List<string> { "package main", "", "import (" };
        l.AddRange(imports.Select(i => "\t" + Q(i)));
        l.AddRange([")", "", "func main() {"]);
        l.AddRange(pre);
        l.AddRange([$"\treq, err := http.NewRequest({Q(r.Method)}, {Q(r.Url)}, {payload})", "\tif err != nil {", "\t\tpanic(err)", "\t}"]);
        l.AddRange(r.Headers.Select(h => $"\treq.Header.Add({Q(h.Key)}, {Q(h.Value)})"));
        l.AddRange(after);
        l.AddRange(["\tres, err := http.DefaultClient.Do(req)", "\tif err != nil {", "\t\tpanic(err)", "\t}", "\tdefer res.Body.Close()", "\tbody, _ := io.ReadAll(res.Body)", "\tfmt.Println(string(body))", "}"]);
        return Join(l);
    }

    static string CSharp(CodeRequest r)
    {
        var l = new List<string> { "using System.Net.Http.Headers;", "", "using var client = new HttpClient();", $"var request = new HttpRequestMessage(new HttpMethod({Q(r.Method)}), {Q(r.Url)});" };
        l.AddRange(r.Headers.Where(h => !h.Key.Equals("Content-Type", StringComparison.OrdinalIgnoreCase)).Select(h => $"request.Headers.TryAddWithoutValidation({Q(h.Key)}, {Q(h.Value)});"));
        switch (r.BodyKind)
        {
            case CodeRequest.Kind.Text: l.Add($"request.Content = new StringContent({Q(r.Text)});"); break;
            case CodeRequest.Kind.Urlencoded:
                l.Add("request.Content = new FormUrlEncodedContent(new[]"); l.Add("{"); l.AddRange(r.Fields.Select(f => $"    new KeyValuePair<string, string>({Q(f.Key)}, {Q(f.Value)}),")); l.Add("});"); break;
            case CodeRequest.Kind.Form:
                l.Add("var content = new MultipartFormDataContent();");
                l.AddRange(r.Parts.Select(p => p.IsFile ? $"content.Add(new StreamContent(File.OpenRead({Q(p.Value)})), {Q(p.Key)}, {Q(FileName(p.Value))});" : $"content.Add(new StringContent({Q(p.Value)}), {Q(p.Key)});"));
                l.Add("request.Content = content;"); break;
            case CodeRequest.Kind.File: l.Add($"request.Content = new StreamContent(File.OpenRead({Q(r.FilePath)}));"); break;
        }
        if (r.ContentType is { } ct && r.BodyKind is not CodeRequest.Kind.None and not CodeRequest.Kind.Form)
            l.Add($"request.Content.Headers.ContentType = MediaTypeHeaderValue.Parse({Q(ct)});");
        l.AddRange(["var response = await client.SendAsync(request);", "Console.WriteLine(await response.Content.ReadAsStringAsync());"]);
        return Join(l);
    }

    static string Swift(CodeRequest r)
    {
        var l = new List<string> { "import Foundation", "", $"var request = URLRequest(url: URL(string: {Q(r.Url)})!)", $"request.httpMethod = {Q(r.Method)}" };
        l.AddRange(r.Headers.Select(h => $"request.addValue({Q(h.Value)}, forHTTPHeaderField: {Q(h.Key)})"));
        switch (r.BodyKind)
        {
            case CodeRequest.Kind.Text: l.Add($"request.httpBody = Data({Q(r.Text)}.utf8)"); break;
            case CodeRequest.Kind.Urlencoded: l.Add($"request.httpBody = Data({Q(r.UrlencodedText)}.utf8)"); break;
            case CodeRequest.Kind.File: l.Add($"request.httpBody = try Data(contentsOf: URL(fileURLWithPath: {Q(r.FilePath)}))"); break;
            case CodeRequest.Kind.Form:
                l.AddRange(["let boundary = \"Boundary-\\(UUID().uuidString)\"", "var body = Data()"]);
                foreach (var p in r.Parts)
                {
                    if (p.IsFile)
                    {
                        l.Add("body.append(Data(\"--\\(boundary)\\r\\nContent-Disposition: form-data; name=\\\"" + Esc(p.Key) + "\\\"; filename=\\\"" + Esc(FileName(p.Value)) + "\\\"\\r\\nContent-Type: application/octet-stream\\r\\n\\r\\n\".utf8))");
                        l.Add($"body.append(try Data(contentsOf: URL(fileURLWithPath: {Q(p.Value)})))");
                    }
                    else
                    {
                        l.Add("body.append(Data(\"--\\(boundary)\\r\\nContent-Disposition: form-data; name=\\\"" + Esc(p.Key) + "\\\"\\r\\n\\r\\n\".utf8))");
                        l.Add($"body.append(Data({Q(p.Value)}.utf8))");
                    }
                    l.Add("body.append(Data(\"\\r\\n\".utf8))");
                }
                l.Add("body.append(Data(\"--\\(boundary)--\\r\\n\".utf8))");
                l.Add("request.setValue(\"multipart/form-data; boundary=\\(boundary)\", forHTTPHeaderField: \"Content-Type\")");
                l.Add("request.httpBody = body");
                break;
        }
        l.AddRange(["", "let (data, _) = try await URLSession.shared.data(for: request)", "print(String(decoding: data, as: UTF8.self))"]);
        return Join(l);
    }
}
