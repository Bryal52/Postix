/// Snippet menus for the script tabs, in the spirit of Postman's snippet list.
struct Snippet: Identifiable {
    var id: String { title }
    let title: String
    let code: String
}

enum Snippets {
    static let pre: [Snippet] = [
        Snippet(title: "Set an environment variable", code: #"pm.environment.set("variable_key", "variable_value");"#),
        Snippet(title: "Get a variable", code: #"const value = pm.variables.get("variable_key");"#),
        Snippet(title: "Set a local variable", code: #"pm.variables.set("variable_key", "variable_value");"#),
        Snippet(title: "Add / replace a header", code: #"pm.request.headers.upsert({ key: "X-Request-Id", value: pm.variables.replaceIn("{{$guid}}") });"#),
        Snippet(title: "New sessionId (UUID v1)", code: #"pm.environment.set("sessionId", require("uuid").v1());"#),
        Snippet(title: "Remove a header", code: #"pm.request.headers.remove("Header-Name");"#),
        Snippet(title: "Add a query parameter", code: #"pm.request.url.query.upsert({ key: "page", value: String(pm.info.iteration + 1) });"#),
        Snippet(title: "Change the JSON body", code: """
        const body = JSON.parse(pm.request.body.raw || "{}");
        body.requestNumber = pm.info.iteration + 1;
        pm.request.body.raw = JSON.stringify(body);
        """),
        Snippet(title: "Get a token with pm.sendRequest", code: """
        pm.sendRequest({
            url: "https://example.com/oauth/token",
            method: "POST",
            header: { "Content-Type": "application/json" },
            body: { mode: "raw", raw: JSON.stringify({ client_id: "id", client_secret: "secret" }) }
        }, function (err, res) {
            if (err) { console.error(err); return; }
            pm.environment.set("token", res.json().access_token);
        });
        """),
        Snippet(title: "HMAC-SHA256 signature header", code: """
        const CryptoJS = require("crypto-js");
        const signature = CryptoJS.HmacSHA256(pm.request.body.raw || "", pm.environment.get("secret") || "").toString();
        pm.request.headers.upsert({ key: "X-Signature", value: signature });
        """),
        Snippet(title: "Skip some requests", code: """
        if (pm.info.iteration % 2 === 1) {
            pm.execution.skipRequest();
        }
        """),
        Snippet(title: "Log the request", code: #"console.log(pm.request.method, pm.request.url.toString());"#),
    ]

    static let post: [Snippet] = [
        Snippet(title: "Status code: Code is 200", code: """
        pm.test("Status code is 200", function () {
            pm.response.to.have.status(200);
        });
        """),
        Snippet(title: "Status code: Successful POST request", code: """
        pm.test("Successful POST request", function () {
            pm.expect(pm.response.code).to.be.oneOf([201, 202]);
        });
        """),
        Snippet(title: "Response time is less than 200ms", code: """
        pm.test("Response time is less than 200ms", function () {
            pm.expect(pm.response.responseTime).to.be.below(200);
        });
        """),
        Snippet(title: "Response body: Contains string", code: """
        pm.test("Body matches string", function () {
            pm.expect(pm.response.text()).to.include("string_you_want_to_search");
        });
        """),
        Snippet(title: "Response body: JSON value check", code: """
        pm.test("Your test name", function () {
            var jsonData = pm.response.json();
            pm.expect(jsonData.value).to.eql(100);
        });
        """),
        Snippet(title: "Response body: Is equal to a string", code: """
        pm.test("Body is correct", function () {
            pm.response.to.have.body("response_body_string");
        });
        """),
        Snippet(title: "Response headers: Content-Type header check", code: """
        pm.test("Content-Type is present", function () {
            pm.response.to.have.header("Content-Type");
        });
        """),
        Snippet(title: "Save a value from the response", code: #"pm.environment.set("token", pm.response.json().token);"#),
        Snippet(title: "Log the response", code: #"console.log(pm.response.code, pm.response.text());"#),
    ]
}
