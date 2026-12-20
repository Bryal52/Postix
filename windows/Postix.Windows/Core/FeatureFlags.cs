namespace Postix.Core;

/// Every function of Postix that can be switched off in Settings → Features. All are on by default.
/// Off: no menu, button, tab or shortcut for it, and no work at runtime. Data is never deleted.
/// The ids are the same as on the Mac.
public static class Feature
{
    public const string Grpc = "grpc", GenerateCode = "generateCode", Scripts = "scripts", Visualizer = "visualizer";
    public const string AuthOAuth2 = "auth.oauth2", AuthJwt = "auth.jwt", AuthNtlm = "auth.ntlm", AuthDigest = "auth.digest", AuthAws = "auth.aws";
    public const string Search = "search", Compare = "compare", Examples = "examples", MockServer = "mockServer", Runner = "runner",
        RunnerData = "runnerData", Flows = "flows", Docs = "docs", ForeignImport = "foreignImport", CookieJar = "cookieJar", BugReport = "bugReport";
    public const string NetworkMode = "networkMode", CertificatesProxy = "certificatesProxy";

    public sealed record Info(string Id, string Group, string Title, string Detail);

    public static readonly Info[] All =
    {
        new(Grpc, "Requests", "gRPC requests", "gRPC tabs and \"New gRPC Request\". Saved gRPC requests are kept."),
        new(GenerateCode, "Requests", "Generate Code", "Generate Code (Java, Python, cURL…) from the request bar."),
        new(Scripts, "Requests", "Scripts", "Pre-request and post-response scripts run and the Scripts tab shows. Off: scripts are kept but don't run."),
        new(Visualizer, "Requests", "Visualizer", "pm.visualizer pages in the Visualize tab."),
        new(AuthOAuth2, "Auth types", "OAuth 2.0", "OAuth 2.0 in the Authorization picker, with token sign-in."),
        new(AuthJwt, "Auth types", "JWT Bearer", "JWT Bearer tokens signed on Send."),
        new(AuthNtlm, "Auth types", "NTLM", "NTLM (NTLMv2) sign-in."),
        new(AuthDigest, "Auth types", "Digest", "HTTP Digest sign-in."),
        new(AuthAws, "Auth types", "AWS Signature", "AWS Signature v4."),
        new(Search, "Tools", "Search everything", "Ctrl+K: one search over requests, environments, history and responses."),
        new(Compare, "Tools", "Compare responses", "Compare with… in the response menu."),
        new(Examples, "Tools", "Examples", "Save as Example…, examples under requests."),
        new(MockServer, "Tools", "Mock server", "Start Mock Server on a collection (answers with its examples on 127.0.0.1)."),
        new(Runner, "Tools", "Collection Runner", "Run a collection or a folder."),
        new(RunnerData, "Tools", "Runner data files", "CSV / JSON data files in the Runner (one iteration per row)."),
        new(Flows, "Tools", "Flows", "Flows (Mac only for now)."),
        new(Docs, "Tools", "Documentation", "Docs tab and Export Documentation (HTML). Descriptions are kept."),
        new(ForeignImport, "Tools", "Import OpenAPI, Insomnia, HAR", "Import OpenAPI / Swagger, Insomnia and HAR files. Postman and curl import always work."),
        new(CookieJar, "Tools", "Cookie jar", "Cookies kept between requests (and in pm.cookies.jar). Off: nothing is stored."),
        new(BugReport, "Tools", "\"Report a bug\" button", "The round bug button in the bottom-right corner."),
        new(NetworkMode, "Network", "Online / Offline mode", "The Online / Offline switch. Off: Postix always works online."),
        new(CertificatesProxy, "Network", "Certificates & Proxy", "Client certificates and proxy from Settings. Off: system defaults."),
    };

    public static readonly string[] Groups = { "Requests", "Auth types", "Tools", "Network" };

    /// Switched-off features only (everything else is on). Points at AppSettings.Flags once settings load.
    public static Dictionary<string, bool> Store { get; set; } = new();
    static readonly object gate = new();

    /// Raised with the id after a switch changes.
    public static event Action<string>? Changed;

    public static bool IsOn(string id) { lock (gate) return !Store.TryGetValue(id, out var on) || on; }

    public static void Set(string id, bool on)
    {
        lock (gate) { if (on) Store.Remove(id); else Store[id] = false; }
        Changed?.Invoke(id);
    }

    public static Info Get(string id) => All.First(f => f.Id == id);

    public static string OffNote(string id) => $"\"{Get(id).Title}\" is turned off in Settings → Features.";

    public static string? ForAuth(AuthType t) => t switch
    {
        AuthType.oauth2 => AuthOAuth2, AuthType.jwt => AuthJwt, AuthType.ntlm => AuthNtlm, AuthType.digest => AuthDigest, AuthType.awsv4 => AuthAws,
        _ => null,
    };

    /// null when the auth type may be used; otherwise why the request is refused.
    public static string? AuthRefusal(AuthType t) =>
        ForAuth(t) is { } f && !IsOn(f) ? $"This auth type ({Get(f).Title}) is turned off in Settings → Features." : null;
}
