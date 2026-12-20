import AppKit
import PostixCore
import SwiftUI

extension UICheck {
    /// Settings → Certificates & Proxy: empty state, a certificate row (ready / wrong password), the custom proxy form;
    /// typed values reach the settings file, passwords only the vault. Light and dark pictures.
    static func networkChecks(shot: (String) -> String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-ui-net-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = AppModel(preview: Workspace(), tabs: [])
        let size = NSSize(width: 560, height: 560)

        // Empty
        let vault = MemoryVault()
        let file = dir.appendingPathComponent("network.json")
        let empty = NetworkSettingsModel(config: NetworkConfig(file: file, vault: vault))
        let w0 = Win(NetworkSettingsView(model: empty), model: app, size: size)
        let seg = w0.all(NSSegmentedControl.self).first
        expect(seg?.segmentCount == 3 && seg?.selectedSegment == 0, "network ui: proxy picker has System / None / Custom, System chosen")
        expect(w0.all(NSSecureTextField.self).isEmpty && w0.field(placeholder: "proxy.corp.test") == nil, "network ui: empty — no certificate rows, no proxy form")
        w0.snapshot(shot("47-network-empty"))

        // A certificate (made with openssl when it's there) and the custom proxy
        let p12 = dir.appendingPathComponent("client.p12")
        let haveP12 = makeTestP12(p12, in: dir)
        let model = NetworkSettingsModel(config: NetworkConfig(file: file, vault: vault))
        model.addCertificate()
        let w = Win(NetworkSettingsView(model: model), model: app, size: size)
        expect(w.field(placeholder: "api.bank.test or *.bank.test:8443") != nil && w.all(NSSecureTextField.self).count == 1,
               "network ui: Add Certificate shows a row with host and password")
        w.type("localhost:8443", into: w.field(placeholder: "api.bank.test or *.bank.test:8443"))
        expect(model.settings.certificates.first?.host == "localhost:8443", "network ui: typed host reaches the settings")
        model.settings.certificates[0].path = p12.path
        w.type("wrong-pass", into: w.all(NSSecureTextField.self).first)
        let id = model.settings.certificates[0].id
        expect(vault.get("cert.\(id.uuidString)") == "wrong-pass", "network ui: certificate password goes to the vault")
        if haveP12 {
            expect(model.status(of: model.settings.certificates[0])?.text.contains("wrong password") == true, "network ui: wrong password shown on the row")
            w.type("ui-pass", into: w.all(NSSecureTextField.self).first)
            let st = model.status(of: model.settings.certificates[0])
            expect(st?.ok == true && st?.text.contains("postix-ui-client") == true, "network ui: right password → Ready with the certificate's name: \(st?.text ?? "nil")")
        } else {
            print("  note: openssl not found, certificate status checks skipped")
        }

        // Custom proxy
        model.settings.proxy.mode = .custom
        spin(0.3)
        expect(w.field(placeholder: "proxy.corp.test") != nil && w.all(NSSecureTextField.self).count == 2, "network ui: Custom proxy shows its form")
        w.type("proxy.corp.test", into: w.field(placeholder: "proxy.corp.test"))
        w.type("alice", into: w.field(placeholder: "optional"))
        w.type("proxy-secret", into: w.all(NSSecureTextField.self).last)
        w.type("intranet.test, *.corp.test", into: w.field(placeholder: "intranet.test, *.corp.test"))
        let saved = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        expect(model.settings.proxy.host == "proxy.corp.test" && model.settings.proxy.username == "alice"
               && model.settings.proxy.bypass == "intranet.test, *.corp.test", "network ui: proxy fields reach the settings")
        expect(saved.contains("proxy.corp.test") && saved.contains("localhost:8443") && !saved.contains("proxy-secret") && !saved.contains("ui-pass"),
               "network ui: network.json has the hosts but no passwords")
        expect(vault.get("proxy.password") == "proxy-secret", "network ui: proxy password goes to the vault")
        w.snapshot(shot("48-network-light"))
        let wd = Win(NetworkSettingsView(model: model), model: app, size: size, dark: true)
        wd.snapshot(shot("48-network-dark"))
        Win(NetworkSettingsView(model: empty), model: app, size: size, dark: true).snapshot(shot("43-network-empty-dark"))

        // Removing the row takes its password with it
        model.remove(id)
        spin(0.3)
        expect(model.settings.certificates.isEmpty && vault.get("cert.\(id.uuidString)") == nil, "network ui: removing a certificate removes its password")
    }

    /// A throwaway self-signed client certificate in a .p12 (password "ui-pass"); false when openssl isn't there.
    private static func makeTestP12(_ out: URL, in dir: URL) -> Bool {
        guard let openssl = ["/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "/usr/bin/openssl"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return false }
        let key = dir.appendingPathComponent("ui.key").path, pem = dir.appendingPathComponent("ui.pem").path
        for args in [["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", pem, "-days", "1", "-subj", "/CN=postix-ui-client"],
                     ["pkcs12", "-export", "-in", pem, "-inkey", key, "-out", out.path, "-passout", "pass:ui-pass"]] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: openssl)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return false }
            p.waitUntilExit()
            if p.terminationStatus != 0 { return false }
        }
        return true
    }
}
