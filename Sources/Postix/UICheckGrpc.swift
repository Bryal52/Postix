import AppKit
import PostixCore
import SwiftUI

extension UICheck {
    /// gRPC tab: new request, types from a .proto, method picker fills an example, Invoke shows the messages.
    /// With POSTIX_GRPC_TEST=host:port (the Java test server running) the call goes to the real server.
    static func grpcChecks(shot: (String) -> String) {
        let app = AppModel(preview: Workspace(), tabs: [])
        app.newGrpcTab()
        let tabId = app.selectedId
        expect(app.tab(tabId)?.spec.isGrpc == true && app.tab(tabId)?.spec.method == "GRPC", "grpc: New gRPC Request opens a gRPC tab")
        expect(app.tab(tabId)?.method == "GRPC", "grpc: a new tab says GRPC before it has an address")
        // "+" offers HTTP and gRPC
        for dark in [false, true] {
            let w = Win(NewTabMenu().padding(4).background(Palette.surface), model: app, size: NSSize(width: 320, height: 150), dark: dark)
            w.snapshot(shot("57-new-tab-menu-\(dark ? "dark" : "light")"))
        }
        let before = app.tabs.count
        app.addTab()
        expect(app.tabs.count == before + 1 && app.tab(app.selectedId)?.spec.isGrpc == false, "new tab: HTTP choice / ⌘T gives an HTTP request")
        app.select(tabId)
        let session = app.grpcSession(tabId)
        guard let schema = try? ProtoParser.load(main: "payments.proto", source: grpcTestProto) else { expect(false, "grpc ui: proto parses"); return }
        session.schema = schema
        session.schemaStatus = "6 methods in 1 service · from payments.proto"
        let live = ProcessInfo.processInfo.environment["POSTIX_GRPC_TEST"]
        var g = GrpcSpec()
        g.url = live ?? "localhost:50551"
        g.source = .protoFile
        g.protoPath = "~/protos/payments.proto"
        g.method = "postix.test.Payments/Transfer"
        g.message = ProtoJSON(schema: schema).example("postix.test.TransferRequest")
        g.metadata = [KV("x-trace", "ui-1")]
        if let i = app.tabs.firstIndex(where: { $0.id == tabId }) { app.tabs[i].spec.grpc = g }
        session.schemaKey = GrpcSession.key(g, url: g.url)
        expect(g.message.contains("\"fromCard\"") && g.message.contains("\"currency\": \"UZS\""), "grpc ui: example message from the types")

        if let live {
            // Online for the real call (local anyway)
            Task { await session.invoke(g, url: live, metadata: [("x-trace", "ui-1")], messageText: #"{"fromCard":"8600","money":{"amount":"500","currency":"USD"}}"#) }
            spin(10) { !session.running && session.exchange?.statusCode != nil }
            let ex = session.exchange
            expect(ex?.statusCode == 0 && ex?.items.count == 2 && ex?.items.last?.json.contains("\"id\": \"T-8600\"") == true &&
                   ex?.headers.contains { $0.name == "x-trace" && $0.value == "ui-1" } == true && ex?.trailers.contains { $0.name == "x-done" } == true,
                   "grpc ui: Invoke against the real server (\(ex?.statusName ?? ex?.error ?? "?"))")
            // Error status
            var f = g; f.method = "postix.test.Payments/Fail"
            Task { await session.invoke(f, url: live, metadata: [], messageText: "{}") }
            spin(10) { !session.running && session.exchange?.statusCode != nil }
            expect(session.exchange?.statusCode == 7 && session.exchange?.statusMessage.contains("card blocked") == true, "grpc ui: error status shown")
            for dark in [false, true] {
                let w = Win(ContentView(), model: app, dark: dark)
                spin(0.6)
                w.snapshot(shot("55-grpc-error-\(dark ? "dark" : "light")"))
            }
            // Reflection from the window's session
            var r = g; r.source = .reflection
            let fresh = GrpcSession()
            Task { await fresh.loadSchema(r, url: live, metadata: []) }
            spin(10) { !fresh.loading && (fresh.schema != nil || fresh.schemaError != nil) }
            expect(fresh.schema?.method("postix.test.Payments/Chat") != nil && fresh.schemaStatus.contains("server reflection"), "grpc ui: Load Types by reflection (\(fresh.schemaError ?? fresh.schemaStatus))")
            // Bidirectional: open, send more, end
            var b = g; b.method = "postix.test.Payments/Chat"
            Task { await session.invoke(b, url: live, metadata: [], messageText: #"{"text":"one"}"#) }
            spin(5) { session.streamOpen && (session.exchange?.items.count ?? 0) >= 2 }
            Task { await session.sendMore(#"{"text":"two"}"#) }
            spin(5) { (session.exchange?.items.count ?? 0) >= 4 }
            Task { await session.endStream() }
            spin(5) { !session.running }
            expect(session.exchange?.items.map(\.outgoing) == [true, false, true, false] && session.exchange?.items.last?.json.contains("TWO") == true && session.exchange?.statusCode == 0,
                   "grpc ui: bidirectional stream: send more, end stream")
            // Invoke the unary call again for the pictures below
            Task { await session.invoke(g, url: live, metadata: [("x-trace", "ui-1")], messageText: #"{"fromCard":"8600","money":{"amount":"500","currency":"USD"},"tags":["vip"]}"#) }
            spin(10) { !session.running && session.exchange?.statusCode != nil }
        } else {
            var ex = GrpcExchange()
            ex.method = g.method
            ex.items = [.init(outgoing: true, json: "{\n  \"fromCard\": \"8600\"\n}", bytes: 6),
                        .init(outgoing: false, json: "{\n  \"id\": \"T-8600\",\n  \"status\": \"approved\"\n}", bytes: 18)]
            ex.headers = [Header("content-type", "application/grpc"), Header("x-trace", "ui-1")]
            ex.trailers = [Header("grpc-status", "0"), Header("x-done", "yes")]
            ex.statusCode = 0
            ex.durationMs = 42
            session.exchange = ex
        }
        for dark in [false, true] {
            let w = Win(ContentView(), model: app, dark: dark)
            spin(0.6)
            w.snapshot(shot("56-grpc-\(dark ? "dark" : "light")"))
        }
        // Saved gRPC requests keep their spec through Postman export/import
        var coll = RequestCollection(name: "Bank gRPC")
        var saved = SavedRequest(name: "Transfer", spec: AppModel.grpcSpec())
        saved.spec.grpc = g
        coll.items = [.request(saved)]
        if let data = try? coll.postmanJSON(), let back = try? RequestCollection(postman: data) {
            if case .request(let r)? = back.items.first {
                expect(r.spec.grpc == g && r.spec.method == "GRPC", "grpc: Postman export/import keeps the gRPC request")
            } else { expect(false, "grpc: exported item back") }
        } else { expect(false, "grpc: export/import ran") }
    }

    static let grpcTestProto = #"""
    syntax = "proto3";
    package postix.test;
    import "google/protobuf/timestamp.proto";
    import "google/protobuf/empty.proto";
    service Payments {
      rpc Transfer (TransferRequest) returns (TransferReply);
      rpc History (HistoryRequest) returns (stream TransferReply);
      rpc Upload (stream Chunk) returns (UploadReply);
      rpc Chat (stream Chunk) returns (stream Chunk);
      rpc Fail (TransferRequest) returns (TransferReply);
      rpc Ping (google.protobuf.Empty) returns (google.protobuf.Empty);
    }
    enum Currency { CURRENCY_UNSPECIFIED = 0; UZS = 1; USD = 2; }
    message Money { int64 amount = 1; Currency currency = 2; }
    message TransferRequest { string from_card = 1; string to_card = 2; Money money = 3; repeated string tags = 5; google.protobuf.Timestamp at = 8; }
    message TransferReply { string id = 1; string status = 2; TransferRequest echo = 3; }
    message HistoryRequest { int32 count = 1; }
    message Chunk { bytes data = 1; string text = 2; }
    message UploadReply { int64 total = 1; int32 chunks = 2; }
    """#
}
