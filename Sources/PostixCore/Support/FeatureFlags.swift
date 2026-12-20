import Foundation

/// Every function of Postix that can be switched off in Settings → Features. All are on by default.
/// Off means: no menu, button, tab or shortcut for it, and no work at runtime. User data is never deleted;
/// switching it back on brings everything back. The same ids are used on Windows.
public enum Feature: String, CaseIterable, Sendable, Identifiable {
    // Requests
    case grpc, generateCode, scripts, visualizer
    // Auth types
    case authOAuth2 = "auth.oauth2", authJWT = "auth.jwt", authNTLM = "auth.ntlm", authDigest = "auth.digest", authAWS = "auth.aws"
    // Tools
    case search, compare, examples, mockServer, runner, runnerData, flows, docs, foreignImport, cookieJar, bugReport
    // Network
    case networkMode, certificatesProxy

    public var id: String { rawValue }

    public enum Group: String, CaseIterable, Sendable {
        case requests = "Requests", auth = "Auth types", tools = "Tools", network = "Network"
    }

    public var group: Group {
        switch self {
        case .grpc, .generateCode, .scripts, .visualizer: return .requests
        case .authOAuth2, .authJWT, .authNTLM, .authDigest, .authAWS: return .auth
        case .search, .compare, .examples, .mockServer, .runner, .runnerData, .flows, .docs, .foreignImport, .cookieJar, .bugReport: return .tools
        case .networkMode, .certificatesProxy: return .network
        }
    }

    public var title: String {
        switch self {
        case .grpc: return "gRPC requests"
        case .generateCode: return "Generate Code"
        case .scripts: return "Scripts"
        case .visualizer: return "Visualizer"
        case .authOAuth2: return "OAuth 2.0"
        case .authJWT: return "JWT Bearer"
        case .authNTLM: return "NTLM"
        case .authDigest: return "Digest"
        case .authAWS: return "AWS Signature"
        case .search: return "Search everything"
        case .compare: return "Compare responses"
        case .examples: return "Examples"
        case .mockServer: return "Mock server"
        case .runner: return "Collection Runner"
        case .runnerData: return "Runner data files"
        case .flows: return "Flows"
        case .docs: return "Documentation"
        case .foreignImport: return "Import OpenAPI, Insomnia, HAR"
        case .cookieJar: return "Cookie jar"
        case .bugReport: return "\"Report a bug\" button"
        case .networkMode: return "Online / Offline mode"
        case .certificatesProxy: return "Certificates & Proxy"
        }
    }

    public var detail: String {
        switch self {
        case .grpc: return "gRPC tabs and \"New gRPC Request\". Saved gRPC requests are kept."
        case .generateCode: return "Generate Code… in the </> menu (cURL, Java, Python…)."
        case .scripts: return "Pre-request and post-response scripts run and the Scripts tab shows. Off: scripts are kept but don't run."
        case .visualizer: return "pm.visualizer pages in the Visualize tab."
        case .authOAuth2: return "OAuth 2.0 in the Authorization picker, with token sign-in."
        case .authJWT: return "JWT Bearer tokens signed on Send."
        case .authNTLM: return "NTLM (NTLMv2) sign-in."
        case .authDigest: return "HTTP Digest sign-in."
        case .authAWS: return "AWS Signature v4."
        case .search: return "⌘K: one search over requests, environments, history and responses."
        case .compare: return "Compare with… in the response menu."
        case .examples: return "Save as Example…, examples under requests."
        case .mockServer: return "Start Mock Server on a collection (answers with its examples on 127.0.0.1)."
        case .runner: return "Run a collection or a folder."
        case .runnerData: return "CSV / JSON data files in the Runner (one iteration per row)."
        case .flows: return "Flows in the left rail: requests one after another with values passed along."
        case .docs: return "Docs tab and Export Documentation (HTML). Descriptions are kept."
        case .foreignImport: return "Import OpenAPI / Swagger, Insomnia and HAR files. Postman and curl import always work."
        case .cookieJar: return "Cookies kept between requests (and in pm.cookies.jar). Off: nothing is stored."
        case .bugReport: return "The round bug button in the bottom-right corner."
        case .networkMode: return "The Online / Offline switch. Off: Postix always works online."
        case .certificatesProxy: return "Client certificates and proxy from Settings. Off: system defaults."
        }
    }

    public var icon: String {
        switch self {
        case .grpc: return "bolt.horizontal"
        case .generateCode: return "chevron.left.forwardslash.chevron.right"
        case .scripts: return "curlybraces"
        case .visualizer: return "chart.bar.xaxis"
        case .authOAuth2, .authJWT, .authNTLM, .authDigest, .authAWS: return "key"
        case .search: return "magnifyingglass"
        case .compare: return "arrow.left.arrow.right"
        case .examples: return "doc.text"
        case .mockServer: return "server.rack"
        case .runner: return "play.rectangle"
        case .runnerData: return "tablecells"
        case .flows: return "point.3.connected.trianglepath.dotted"
        case .docs: return "book"
        case .foreignImport: return "square.and.arrow.down"
        case .cookieJar: return "tray.full"
        case .bugReport: return "ladybug"
        case .networkMode: return "wifi"
        case .certificatesProxy: return "network.badge.shield.half.filled"
        }
    }

    /// Every function is on until switched off.
    public var defaultOn: Bool { true }

    public var key: String { "feature." + rawValue }

    /// Where the switches live (UserDefaults; tests may swap it).
    nonisolated(unsafe) public static var store: UserDefaults = .standard

    public var isOn: Bool { (Self.store.object(forKey: key) as? Bool) ?? defaultOn }

    public func set(_ on: Bool) {
        Self.store.set(on, forKey: key)
        NotificationCenter.default.post(name: Feature.changed, object: self)
    }

    /// Posted with the feature as object when a switch changes.
    public static let changed = Notification.Name("PostixFeatureChanged")

    public static func isOn(_ f: Feature) -> Bool { f.isOn }

    /// The note shown instead of silently doing nothing.
    public var offNote: String { "\"\(title)\" is turned off in Settings → Features." }

    /// The feature switch that governs an auth type, if any.
    public static func forAuth(_ t: AuthType) -> Feature? {
        switch t {
        case .oauth2: return .authOAuth2
        case .jwt: return .authJWT
        case .ntlm: return .authNTLM
        case .digest: return .authDigest
        case .awsV4: return .authAWS
        default: return nil
        }
    }

    /// nil when the auth type may be used; otherwise why the request is refused.
    public static func authRefusal(_ t: AuthType) -> String? {
        guard let f = forAuth(t), !f.isOn else { return nil }
        return "This auth type (\(f.title)) is turned off in Settings → Features."
    }
}
