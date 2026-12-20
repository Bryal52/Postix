import Foundation
import PostixCore

extension Tests {
    /// The test service: the same file the Java test server is built from.
    static let paymentsProto = #"""
syntax = "proto3";
package postix.test;

import "google/protobuf/timestamp.proto";
import "google/protobuf/wrappers.proto";
import "google/protobuf/struct.proto";
import "google/protobuf/empty.proto";
import "google/protobuf/duration.proto";

// Payments between cards.
service Payments {
  rpc Transfer (TransferRequest) returns (TransferReply);
  rpc History (HistoryRequest) returns (stream TransferReply);
  rpc Upload (stream Chunk) returns (UploadReply);
  rpc Chat (stream Chunk) returns (stream Chunk);
  rpc Fail (TransferRequest) returns (TransferReply);
  rpc Ping (google.protobuf.Empty) returns (google.protobuf.Empty);
}

enum Currency {
  CURRENCY_UNSPECIFIED = 0;
  UZS = 1;
  USD = 2;
}

message Money {
  int64 amount = 1;
  Currency currency = 2;
}

message TransferRequest {
  string from_card = 1;
  string to_card = 2;
  Money money = 3;
  map<string, string> meta = 4;
  repeated string tags = 5;
  oneof note {
    string text = 6;
    bytes raw = 7;
  }
  google.protobuf.Timestamp at = 8;
  google.protobuf.StringValue comment = 9;
  bool urgent = 10;
  double rate = 11;
  google.protobuf.Struct extra = 12;
  google.protobuf.Duration hold = 13;
  repeated Money parts = 14;
  map<int32, Money> by_id = 15;
  uint64 big = 16;
  sint32 delta = 17;
  fixed32 code = 18;
  float ratio = 19;
  Inner inner = 20;
  message Inner { string x = 1; repeated int32 nums = 2; }
}

message TransferReply {
  string id = 1;
  string status = 2;
  TransferRequest echo = 3;
}

message HistoryRequest { int32 count = 1; }
message Chunk { bytes data = 1; string text = 2; }
message UploadReply { int64 total = 1; int32 chunks = 2; }
"""#

    static func grpcTests() {
        // MARK: HPACK (RFC 7541 appendix C)
        func hex(_ s: String) -> [UInt8] { stride(from: 0, to: s.count, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! } }
        let vectors = ["www.example.com": "f1e3c2e5f23a6ba0ab90f4ff", "no-cache": "a8eb10649cbf", "custom-value": "25a849e95bb8e8b4bf",
                       "302": "6402", "private": "aec3771a4b", "Mon, 21 Oct 2013 20:13:21 GMT": "d07abe941054d444a8200595040b8166e082a62d1bff",
                       "https://www.example.com": "9d29ad171863c78f0b97c8e9ae82ae43d3", "gzip": "9bd9ab",
                       "foo=ASDJKHQKBZXOQWEOPIUAXQWEOIU; max-age=3600; version=1": "94e7821dd7f2e6c7b335dfdfcd5b3960d5af27087f3672c1ab270fb5291f9587316065c003ed4ee5b1063d5007"]
        for (text, h) in vectors {
            check(HPACK.huffmanEncode(Array(text.utf8)) == hex(h), "hpack: huffman encode \(text)")
            check((try? HPACK.huffmanDecode(hex(h))) == Array(text.utf8), "hpack: huffman decode \(text)")
        }
        check((try? HPACK.huffmanDecode([0xff, 0xff, 0xff, 0xff])) == nil, "hpack: EOS in a string is an error")
        // C.4: requests with Huffman, sharing one dynamic table
        let d = HPACK.Decoder()
        let r1 = try? d.decode(Data(hex("828684418cf1e3c2e5f23a6ba0ab90f4ff")))
        check(r1.map { $0.map { "\($0.0)=\($0.1)" } } == [":method=GET", ":scheme=http", ":path=/", ":authority=www.example.com"], "hpack: C.4.1")
        let r2 = try? d.decode(Data(hex("828684be5886a8eb10649cbf")))
        check(r2.map { $0.map { "\($0.0)=\($0.1)" } } == [":method=GET", ":scheme=http", ":path=/", ":authority=www.example.com", "cache-control=no-cache"], "hpack: C.4.2 uses the dynamic table")
        let r3 = try? d.decode(Data(hex("828785bf408825a849e95ba97d7f8925a849e95bb8e8b4bf")))
        check(r3?.last.map { "\($0.0)=\($0.1)" } == "custom-key=custom-value" && r3?[3].1 == "www.example.com", "hpack: C.4.3")
        let enc = HPACK.encode([("Content-Type", "application/grpc"), ("x-ü", "ä")])
        check((try? HPACK.Decoder().decode(enc)).map { $0.map { "\($0.0)=\($0.1)" } } == ["content-type=application/grpc", "x-ü=ä"], "hpack: our literals read back")

        // MARK: .proto parsing
        guard let schema = try? ProtoParser.load(main: "payments.proto", source: paymentsProto) else { check(false, "grpc: payments.proto parses"); return }
        check(schema.services.map(\.fullName) == ["postix.test.Payments"] && schema.methods.count == 6, "grpc: service and methods")
        check(schema.method("/postix.test.Payments/History").map { !$0.clientStreaming && $0.serverStreaming } == true &&
              schema.method("postix.test.Payments/Chat").map { $0.clientStreaming && $0.serverStreaming } == true &&
              schema.method("postix.test.Payments/Ping")?.input == "google.protobuf.Empty", "grpc: streaming kinds and well-known imports")
        let tr = schema.messages["postix.test.TransferRequest"]
        check(tr?.field(named: "fromCard")?.number == 1 && tr?.field(named: "from_card")?.jsonName == "fromCard", "grpc: JSON names")
        check(tr?.field(named: "byId")?.typeName == "postix.test.TransferRequest.ByIdEntry" && schema.messages["postix.test.TransferRequest.ByIdEntry"]?.isMapEntry == true, "grpc: map entries")
        check(tr?.field(named: "inner")?.typeName == "postix.test.TransferRequest.Inner" && tr?.field(named: "money")?.typeName == "postix.test.Money", "grpc: nested and package-relative types")
        check(tr?.field(named: "text")?.oneof == 0 && tr?.oneofs == ["note"] && tr?.field(named: "tags")?.packed == false && schema.messages["postix.test.TransferRequest.Inner"]?.field(named: "nums")?.packed == true, "grpc: oneof and packing")
        check(schema.enums["postix.test.Currency"]?.number("USD") == 2, "grpc: enums")
        let bad = #"syntax = "proto3"; message A { Missing m = 1; }"#
        check({ do { _ = try ProtoParser.load(main: "a.proto", source: bad); return false } catch { return "\(error.localizedDescription)".contains("Missing") } }(), "grpc: unknown type is explained")
        let warn = try? ProtoParser.load(main: "w.proto", source: #"syntax = "proto3"; import "google/api/annotations.proto"; message A { string a = 1 [json_name = "AA", deprecated = true]; } service S { rpc M (A) returns (A) { option (google.api.http) = { get: "/v1/a" }; } }"#)
        check(warn?.warnings == ["Import not found: google/api/annotations.proto"] && warn?.messages["A"]?.fields.first?.jsonName == "AA" && warn?.methods.count == 1, "grpc: options and missing option-only imports")

        // MARK: JSON ⇄ protobuf
        let codec = ProtoJSON(schema: schema)
        let json = #"{"fromCard":"8600 1234","to_card":"9860","money":{"amount":"9007199254740993","currency":"USD"},"meta":{"k":"v","a":"b"},"tags":["x","y"],"text":"hi","at":"2026-12-17T10:00:00.123456789Z","comment":"c","urgent":true,"rate":1.5,"extra":{"n":1,"s":"t","l":[true,null],"o":{"z":false}},"hold":"1.500s","parts":[{"amount":1},{"amount":"2"}],"byId":{"7":{"amount":7}},"big":"18446744073709551615","delta":-3,"code":4294967295,"ratio":0.25,"inner":{"x":"q","nums":[1,2,300]}}"#
        do {
            let bin = try codec.encode(json: json, as: "postix.test.TransferRequest")
            let back = try codec.decode(bin, as: "postix.test.TransferRequest")
            let o = try JSONSerialization.jsonObject(with: Data(back.utf8)) as? [String: Any] ?? [:]
            check((o["money"] as? [String: Any])?["amount"] as? String == "9007199254740993" && (o["money"] as? [String: Any])?["currency"] as? String == "USD", "grpc json: int64 exact, enum by name")
            check(o["at"] as? String == "2026-12-17T10:00:00.123456789Z" && o["hold"] as? String == "1.500s" && o["comment"] as? String == "c", "grpc json: Timestamp, Duration, wrappers")
            check(o["big"] as? String == "18446744073709551615" && o["delta"] as? Int == -3 && o["code"] as? Int == 4294967295 && o["ratio"] as? Double == 0.25, "grpc json: uint64, sint32, fixed32, float")
            check(((o["extra"] as? [String: Any])?["l"] as? [Any])?.count == 2 && ((o["byId"] as? [String: Any])?["7"] as? [String: Any])?["amount"] as? String == "7", "grpc json: Struct and int map keys")
            check(((o["inner"] as? [String: Any])?["nums"] as? [Int]) == [1, 2, 300] && o["text"] as? String == "hi" && o["raw"] == nil, "grpc json: packed repeated, oneof member")
            check(back.hasPrefix("{\n  \"fromCard\"") && back.contains("\"urgent\": true"), "grpc json: fields in declaration order, pretty")
        } catch { check(false, "grpc json round trip: \(error.localizedDescription)") }
        func err(_ j: String) -> String { do { _ = try codec.encode(json: j, as: "postix.test.TransferRequest"); return "" } catch { return error.localizedDescription } }
        check(err(#"{"nope":1}"#).contains("Unknown field \"nope\"") && err(#"{"money":{"currency":"EUR"}}"#).contains("USD") &&
              err(#"{"text":"a","raw":"YQ=="}"#).contains("only one of") && err(#"{"delta":1.5}"#).contains("whole number") && err("{").contains("not valid JSON"),
              "grpc json: helpful errors")
        let defaults = (try? codec.decode(Data(), as: "postix.test.TransferRequest")) ?? ""
        check(defaults.contains("\"fromCard\": \"\"") && defaults.contains("\"tags\": []") && defaults.contains("\"money\": null") && !defaults.contains("\"text\""), "grpc json: defaults shown, unset oneof left out")
        let sample = codec.example("postix.test.TransferRequest")
        check((try? codec.encode(json: sample, as: "postix.test.TransferRequest")) != nil && sample.contains("\"currency\": \"UZS\""), "grpc: example message is valid")

        // MARK: protoc interop (when protoc is installed)
        let protoc = ["/opt/homebrew/bin/protoc", "/usr/local/bin/protoc"].first { FileManager.default.isExecutableFile(atPath: $0) }
        if let protoc {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-grpc-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            try? paymentsProto.write(to: dir.appendingPathComponent("payments.proto"), atomically: true, encoding: .utf8)
            func run(_ args: [String], input: Data? = nil) -> Data? {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: protoc)
                p.arguments = args
                p.currentDirectoryURL = dir
                let out = Pipe(), inp = Pipe()
                p.standardOutput = out; p.standardInput = inp; p.standardError = Pipe()
                guard (try? p.run()) != nil else { return nil }
                if let input { inp.fileHandleForWriting.write(input) }
                try? inp.fileHandleForWriting.close()
                let d = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                return p.terminationStatus == 0 ? d : nil
            }
            _ = run(["--include_imports", "--descriptor_set_out=set.pb", "payments.proto"])
            if let set = try? Data(contentsOf: dir.appendingPathComponent("set.pb")), let fromDesc = try? ProtoDescriptors.schema(descriptorSet: set) {
                func shape(_ s: ProtoSchema) -> [String] {
                    s.messages.values.flatMap { m in m.fields.map { "\(m.fullName).\($0.name)=\($0.number):\($0.kind.rawValue):\($0.typeName ?? ""):\($0.isRepeated):\($0.packed):\($0.jsonName)" } }.sorted()
                }
                check(shape(fromDesc) == shape(schema) && fromDesc.methods == schema.methods, "grpc: our .proto parser matches protoc's descriptors")
            } else { check(false, "grpc: protoc descriptor set read") }
            if let bin = try? codec.encode(json: json, as: "postix.test.TransferRequest"),
               let text = run(["--decode=postix.test.TransferRequest", "payments.proto"], input: bin).map({ String(decoding: $0, as: UTF8.self) }) {
                check(text.contains("amount: 9007199254740993") && text.contains("currency: USD") && text.contains("big: 18446744073709551615") &&
                      text.contains("delta: -3") && text.contains("nanos: 123456789") && text.contains("nums: 300"), "grpc: protoc reads what we write")
            } else { check(false, "grpc: protoc --decode ran") }
            let textIn = "from_card: \"P\" money { amount: -5 currency: UZS } tags: \"a\" raw: \"\\001\\002\" inner { nums: [1, 2] } by_id { key: 3 value { amount: 9 } }"
            if let bin = run(["--encode=postix.test.TransferRequest", "payments.proto"], input: Data(textIn.utf8)),
               let j = try? codec.decode(bin, as: "postix.test.TransferRequest"),
               let o = try? JSONSerialization.jsonObject(with: Data(j.utf8)) as? [String: Any] {
                check((o["money"] as? [String: Any])?["amount"] as? String == "-5" && o["raw"] as? String == "AQI=" && ((o["byId"] as? [String: Any])?["3"] as? [String: Any])?["amount"] as? String == "9",
                      "grpc: we read what protoc writes")
            } else { check(false, "grpc: protoc --encode ran") }
        } else {
            print("  (protoc not installed: skipped the protoc cross-checks)")
        }

        // MARK: Addresses
        check((try? Grpc.target("localhost:50051")) == H2Connection.Target(host: "localhost", port: 50051, tls: false) &&
              (try? Grpc.target("grpcs://api.bank.test")) == H2Connection.Target(host: "api.bank.test", port: 443, tls: true) &&
              (try? Grpc.target("https://[::1]:8443/x")) == H2Connection.Target(host: "::1", port: 8443, tls: true) &&
              (try? Grpc.target("host:99999")) == nil, "grpc: server addresses")
        check(Grpc.frame(Data([1, 2])) == Data([0, 0, 0, 0, 2, 1, 2]), "grpc: message framing")
    }

    /// Live calls against a running server (the Java test server): postix-check --grpc-live localhost:50551 [tls-port]
    static func grpcLive(_ address: String, tlsAddress: String?) -> Int32 {
        let sem = DispatchSemaphore(value: 0)
        Task {
            await grpcLiveRun(address, tlsAddress: tlsAddress)
            sem.signal()
        }
        sem.wait()
        print(failures == 0 ? "grpc-live: OK" : "grpc-live: \(failures) failure(s)")
        return failures == 0 ? 0 : 1
    }

    static func grpcLiveRun(_ address: String, tlsAddress: String?) async {
        guard let schema = try? ProtoParser.load(main: "payments.proto", source: paymentsProto) else { return }
        let codec = ProtoJSON(schema: schema)

        /// One call: sends the messages, collects everything until the status.
        func call(_ target: H2Connection.Target, _ path: String, _ messages: [String], meta: [(String, String)] = [], timeout: TimeInterval? = 10,
                  schema s: ProtoSchema? = nil) async -> (status: GrpcCall.GrpcStatus?, headers: [(String, String)], replies: [String], error: String?) {
            let sc = s ?? schema
            let cj = ProtoJSON(schema: sc)
            guard let m = sc.method(path) else { return (nil, [], [], "no method \(path)") }
            let conn = H2Connection(target: target)
            do { try await conn.start() } catch { return (nil, [], [], error.localizedDescription) }
            defer { conn.close() }
            let box = GrpcReflection.Box()
            let c = GrpcCall(connection: conn, path: path, metadata: meta, timeout: timeout)
            c.onUpdate = { box.push($0) }
            do {
                try await c.start()
                for (i, j) in messages.enumerated() { try await c.send(try cj.encode(json: j, as: m.input), last: !m.clientStreaming && i == messages.count - 1) }
                if m.clientStreaming { try await c.closeSend() }
            } catch { return (nil, [], [], error.localizedDescription) }
            var headers: [(String, String)] = [], replies: [String] = []
            while true {
                guard let u = try? await box.next(timeout: 10) else { return (nil, headers, replies, "timeout") }
                switch u {
                case .headers(let h): headers = h
                case .message(let d): replies.append((try? cj.decode(d, as: m.output)) ?? "<undecodable>")
                case .finished(let st): return (st, headers, replies, nil)
                case .connected: break
                }
            }
        }

        guard let plain = try? Grpc.target(address) else { check(false, "grpc live: address"); return }
        let t0 = Date()
        let unary = await call(plain, "postix.test.Payments/Transfer", [#"{"fromCard":"8600","money":{"amount":"15000000000","currency":"UZS"},"tags":["a","b"],"meta":{"k":"v"},"at":"2026-12-17T10:00:00Z","inner":{"nums":[1,2,3]}}"#],
                               meta: [("x-trace", "t-77"), ("x-blob-bin", Data([0, 1, 2, 255]).base64EncodedString())])
        print("  unary call: \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        check(unary.status?.ok == true, "grpc live: unary OK (\(unary.status?.name ?? unary.error ?? "?") \(unary.status?.message ?? ""))")
        let reply = unary.replies.first.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
        let echo = reply["echo"] as? [String: Any] ?? [:]
        check(reply["id"] as? String == "T-8600" && reply["status"] as? String == "approved" && (echo["money"] as? [String: Any])?["amount"] as? String == "15000000000" &&
              (echo["inner"] as? [String: Any])?["nums"] as? [Int] == [1, 2, 3] && echo["at"] as? String == "2026-12-17T10:00:00Z", "grpc live: the server read our message and we read its reply")
        check(unary.headers.contains { $0.0 == "x-trace" && $0.1 == "t-77" } && unary.headers.contains { $0.0 == "x-blob-bin" } &&
              unary.status?.trailers.contains { $0.name == "x-done" && $0.value == "yes" } == true, "grpc live: metadata both ways, trailers")

        let fail = await call(plain, "postix.test.Payments/Fail", [#"{"fromCard":"1"}"#])
        check(fail.status?.code == 7 && fail.status?.message == "card blocked: проверьте карту", "grpc live: error status and its (UTF-8) message: \(fail.status?.message ?? fail.error ?? "")")
        let stream = await call(plain, "postix.test.Payments/History", [#"{"count":250}"#])
        check(stream.status?.ok == true && stream.replies.count == 250 && stream.replies.last?.contains("H250") == true, "grpc live: server streaming (\(stream.replies.count))")
        let big = Data(count: 300_000).base64EncodedString()
        let upload = await call(plain, "postix.test.Payments/Upload", (1...5).map { _ in "{\"data\":\"\(big)\"}" })
        check(upload.replies.first?.contains("\"total\": \"1500000\"") == true && upload.replies.first?.contains("\"chunks\": 5") == true, "grpc live: client streaming with flow control (1.5 MB)")
        let chat = await call(plain, "postix.test.Payments/Chat", [#"{"text":"hi"}"#, #"{"text":"привет"}"#])
        check(chat.replies.count == 2 && chat.replies[1].contains("ПРИВЕТ"), "grpc live: bidirectional streaming")
        let ping = await call(plain, "postix.test.Payments/Ping", ["{}"])
        check(ping.status?.ok == true && ping.replies == ["{}"], "grpc live: Empty in and out")
        let unimpl = await call(plain, "postix.test.Payments/Transfer", ["{}"], schema: { var s = schema; s.services[0].fullName = "postix.test.Nope"; s.services[0].methods = s.services[0].methods.map { var m = $0; m.service = "postix.test.Nope"; return m }; return s }())
        _ = unimpl
        // Reflection
        do {
            let conn = H2Connection(target: plain)
            try await conn.start()
            let rs = try await GrpcReflection.schema(connection: conn)
            conn.close()
            check(rs.method("postix.test.Payments/Chat")?.clientStreaming == true && rs.messages["postix.test.TransferRequest"]?.fields.count == schema.messages["postix.test.TransferRequest"]?.fields.count &&
                  rs.messages["google.protobuf.Timestamp"] != nil, "grpc live: reflection gives the services and types")
        } catch { check(false, "grpc live: reflection: \(error.localizedDescription)") }
        // Nothing there
        let down = await call(H2Connection.Target(host: "127.0.0.1", port: 1, tls: false), "postix.test.Payments/Ping", ["{}"])
        check(down.error?.contains("nothing answered") == true, "grpc live: no server is explained: \(down.error ?? "")")
        // TLS
        if let tlsAddress, var t = try? Grpc.target("grpcs://" + tlsAddress) {
            let strict = await call(t, "postix.test.Payments/Ping", ["{}"])
            check(strict.error?.contains("TLS") == true, "grpc live: self-signed certificate refused by default: \(strict.error ?? strict.status?.name ?? "")")
            t.insecure = true
            let ok = await call(t, "postix.test.Payments/Transfer", [#"{"fromCard":"tls"}"#])
            check(ok.status?.ok == true && ok.replies.first?.contains("T-tls") == true, "grpc live: TLS (ALPN h2) with insecure allowed")
            let wrong = await call(H2Connection.Target(host: t.host, port: t.port, tls: false), "postix.test.Payments/Ping", ["{}"])
            check(wrong.status?.ok != true, "grpc live: plaintext to a TLS port fails (\(wrong.error ?? wrong.status?.message ?? ""))")
        }
    }
}
