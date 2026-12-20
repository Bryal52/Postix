import AppKit
import Network
import PostixCore

/// The browser part of the OAuth 2.0 authorization code grant: open the sign-in page, then catch the redirect on a
/// loopback address (RFC 8252), or ask for the redirected URL when the callback isn't on this Mac.
@MainActor
enum OAuthBrowser {
    struct Code { var code: String; var verifier: String? }

    /// Opens the sign-in page (the default browser); replaced in the UI check.
    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Asks for the URL the browser ended on, when Postix can't listen there; replaced in the UI check.
    static var askRedirect: (URL) -> String? = { _ in
        let alert = NSAlert()
        alert.messageText = "Paste the redirect URL"
        alert.informativeText = "Sign in in the browser. When it ends on the callback page, copy that page's address (it has ?code=…) and paste it here."
        alert.addButton(withTitle: "Continue"); alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24)); field.placeholderString = "https://…/callback?code=…"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
    static var timeout: TimeInterval = 300

    /// The loopback port Postix can listen on for this callback, if any.
    static func loopbackPort(_ callback: String) -> UInt16? {
        guard let u = URL(string: callback), u.scheme?.lowercased() == "http", let host = u.host?.lowercased(),
              ["127.0.0.1", "localhost", "[::1]", "::1"].contains(host), let port = u.port, port > 0, port < 65536 else { return nil }
        return UInt16(port)
    }

    static func signIn(_ a: RequestAuth) async throws -> Code {
        let state = UUID().uuidString
        let verifier = a.oauthPKCE ? OAuth2.makeVerifier() : nil
        let url = try OAuth2.authorizationURL(a, state: state, verifier: verifier)
        // Offline: don't send the user to a sign-in page Postix couldn't finish with.
        if let why = NetworkMode.blockReason(for: url) { NetworkMode.blocked(); throw TransportError.failed(why) }
        guard let port = loopbackPort(a.oauthCallbackURL) else {
            open(url)
            guard let pasted = askRedirect(url), !pasted.isEmpty else { throw CancellationError() }
            return Code(code: try OAuth2.code(fromCallback: pasted, state: state), verifier: verifier)
        }
        let callbackPath = URL(string: a.oauthCallbackURL)?.path ?? "/"
        let redirected = try await LoopbackCatcher.wait(port: port, path: callbackPath, timeout: timeout) { open(url) }
        Log.info("oauth", "Browser redirect received")
        return Code(code: try OAuth2.code(fromCallback: redirected, state: state), verifier: verifier)
    }
}

/// Listens on 127.0.0.1:port for one GET to `path`, answers with a short page, gives back the full URL.
final class LoopbackCatcher: @unchecked Sendable {
    private let listener: NWListener
    private var continuation: CheckedContinuation<String, Error>?
    private let lock = NSLock()
    private let path: String
    private let port: UInt16

    private init(port: UInt16, path: String) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
        self.path = path; self.port = port
    }

    static func wait(port: UInt16, path: String, timeout: TimeInterval, ready: @escaping @MainActor () -> Void) async throws -> String {
        let c: LoopbackCatcher
        do { c = try LoopbackCatcher(port: port, path: path) } catch {
            throw OAuthError.badCallback("can't listen on 127.0.0.1:\(port) (\(error.localizedDescription))")
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
                c.lock.lock(); c.continuation = cont; c.lock.unlock()
                c.listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: Task { @MainActor in ready() }
                    case .failed(let e): c.finish(.failure(OAuthError.badCallback("can't listen on 127.0.0.1:\(port) (\(e.localizedDescription))")))
                    default: break
                    }
                }
                c.listener.newConnectionHandler = { conn in c.handle(conn) }
                c.listener.start(queue: .global())
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    c.finish(.failure(OAuthError.badCallback("no redirect from the browser within \(Int(timeout / 60)) minutes")))
                }
            }
        } onCancel: { c.finish(.failure(CancellationError())) }
    }

    private func finish(_ r: Result<String, Error>) {
        lock.lock(); let cont = continuation; continuation = nil; lock.unlock()
        guard let cont else { return }
        listener.cancel()
        cont.resume(with: r)
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: .global())
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { conn.cancel(); return }
            let head = String(decoding: data ?? Data(), as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
            let parts = head.split(separator: " ")
            let target = parts.count >= 2 ? String(parts[1]) : ""
            let ours = parts.first == "GET" && (target == self.path || target.hasPrefix(self.path + "?"))
            let page = ours
                ? "<!doctype html><meta charset=utf-8><title>Postix</title><body style=\"font:16px -apple-system,sans-serif;margin:3em\"><h2>Done</h2><p>Postix got the answer. You can close this tab and go back to Postix.</p>"
                : "Not found"
            let reply = "HTTP/1.1 \(ours ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)"
            conn.send(content: Data(reply.utf8), completion: .contentProcessed { _ in conn.cancel() })
            if ours { self.finish(.success("http://127.0.0.1:\(self.port)\(target)")) }
        }
    }
}
