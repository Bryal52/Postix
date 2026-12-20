using System.Diagnostics;
using System.Text;
using System.Text.Json;
using Postix.Core.Grpc;

namespace Postix.Core;

/// gRPC: .proto parsing, descriptors, JSON ⇄ protobuf, addresses, framing (the Mac's GrpcTests.swift),
/// and live calls against the Java test server (`--grpc-live`).
public static partial class SelfTest
{
    /// The test service: the same file the Java test server is built from.
    public const string PaymentsProto = """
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
""";

    public static int GrpcOnly()
    {
        failures = 0;
        GrpcTests();
        Console.WriteLine(failures == 0 ? "selftest-grpc: OK" : $"selftest-grpc: {failures} failed");
        return failures == 0 ? 0 : 1;
    }

    static JsonElement Obj(string json) => JsonDocument.Parse(json).RootElement;
    static string? Str(JsonElement o, params string[] path)
    {
        foreach (var p in path) { if (o.ValueKind != JsonValueKind.Object || !o.TryGetProperty(p, out o)) return null; }
        return o.ValueKind == JsonValueKind.String ? o.GetString() : o.GetRawText();
    }

    static void GrpcTests()
    {
        // .proto parsing
        ProtoSchema schema;
        try { schema = ProtoParser.Load("payments.proto", PaymentsProto); }
        catch (Exception e) { Check(false, $"grpc: payments.proto parses ({e.Message})"); return; }
        Check(schema.Services.Select(s => s.FullName).SequenceEqual(new[] { "postix.test.Payments" }) && schema.Methods.Count() == 6, "grpc: service and methods");
        Check(schema.Method("/postix.test.Payments/History") is { ClientStreaming: false, ServerStreaming: true } &&
              schema.Method("postix.test.Payments/Chat") is { ClientStreaming: true, ServerStreaming: true } &&
              schema.Method("postix.test.Payments/Ping")?.Input == "google.protobuf.Empty", "grpc: streaming kinds and well-known imports");
        var tr = schema.Messages["postix.test.TransferRequest"];
        Check(tr.Field("fromCard")?.Number == 1 && tr.Field("from_card")?.JsonName == "fromCard", "grpc: JSON names");
        Check(tr.Field("byId")?.TypeName == "postix.test.TransferRequest.ByIdEntry" && schema.Messages["postix.test.TransferRequest.ByIdEntry"].IsMapEntry, "grpc: map entries");
        Check(tr.Field("inner")?.TypeName == "postix.test.TransferRequest.Inner" && tr.Field("money")?.TypeName == "postix.test.Money", "grpc: nested and package-relative types");
        Check(tr.Field("text")?.Oneof == 0 && tr.Oneofs.SequenceEqual(new[] { "note" }) && tr.Field("tags")?.Packed == false &&
              schema.Messages["postix.test.TransferRequest.Inner"].Field("nums")?.Packed == true, "grpc: oneof and packing");
        Check(schema.Enums["postix.test.Currency"].NumberOf("USD") == 2, "grpc: enums");
        Check(GrpcError(() => ProtoParser.Load("a.proto", "syntax = \"proto3\"; message A { Missing m = 1; }")).Contains("Missing"), "grpc: unknown type is explained");
        var warn = ProtoParser.Load("w.proto", "syntax = \"proto3\"; import \"google/api/annotations.proto\"; message A { string a = 1 [json_name = \"AA\", deprecated = true]; } service S { rpc M (A) returns (A) { option (google.api.http) = { get: \"/v1/a\" }; } }");
        Check(warn.Warnings.SequenceEqual(new[] { "Import not found: google/api/annotations.proto" }) && warn.Messages["A"].Fields[0].JsonName == "AA" && warn.Methods.Count() == 1,
              "grpc: options and missing option-only imports");

        // JSON ⇄ protobuf
        var codec = new ProtoJson(schema);
        const string json = """{"fromCard":"8600 1234","to_card":"9860","money":{"amount":"9007199254740993","currency":"USD"},"meta":{"k":"v","a":"b"},"tags":["x","y"],"text":"hi","at":"2026-12-17T10:00:00.123456789Z","comment":"c","urgent":true,"rate":1.5,"extra":{"n":1,"s":"t","l":[true,null],"o":{"z":false}},"hold":"1.500s","parts":[{"amount":1},{"amount":"2"}],"byId":{"7":{"amount":7}},"big":"18446744073709551615","delta":-3,"code":4294967295,"ratio":0.25,"inner":{"x":"q","nums":[1,2,300]}}""";
        try
        {
            var bin = codec.Encode(json, "postix.test.TransferRequest");
            var back = codec.Decode(bin, "postix.test.TransferRequest");
            var o = Obj(back);
            Check(Str(o, "money", "amount") == "9007199254740993" && Str(o, "money", "currency") == "USD", "grpc json: int64 exact, enum by name");
            Check(Str(o, "at") == "2026-12-17T10:00:00.123456789Z" && Str(o, "hold") == "1.500s" && Str(o, "comment") == "c", "grpc json: Timestamp, Duration, wrappers");
            Check(Str(o, "big") == "18446744073709551615" && Str(o, "delta") == "-3" && Str(o, "code") == "4294967295" && Str(o, "ratio") == "0.25", "grpc json: uint64, sint32, fixed32, float");
            Check(o.GetProperty("extra").GetProperty("l").GetArrayLength() == 2 && Str(o, "byId", "7", "amount") == "7", "grpc json: Struct and int map keys");
            Check(o.GetProperty("inner").GetProperty("nums").GetRawText().Replace(" ", "").Replace("\n", "") == "[1,2,300]" && Str(o, "text") == "hi" && !o.TryGetProperty("raw", out _),
                  "grpc json: packed repeated, oneof member");
            Check(back.StartsWith("{\n  \"fromCard\"") && back.Contains("\"urgent\": true"), "grpc json: fields in declaration order, pretty");
        }
        catch (Exception e) { Check(false, $"grpc json round trip: {e.Message}"); }
        string Err(string j) => GrpcError(() => codec.Encode(j, "postix.test.TransferRequest"));
        Check(Err("""{"nope":1}""").Contains("Unknown field \"nope\"") && Err("""{"money":{"currency":"EUR"}}""").Contains("USD") &&
              Err("""{"text":"a","raw":"YQ=="}""").Contains("only one of") && Err("""{"delta":1.5}""").Contains("whole number") && Err("{").Contains("not valid JSON"),
              "grpc json: helpful errors");
        var defaults = codec.Decode(Array.Empty<byte>(), "postix.test.TransferRequest");
        Check(defaults.Contains("\"fromCard\": \"\"") && defaults.Contains("\"tags\": []") && defaults.Contains("\"money\": null") && !defaults.Contains("\"text\""),
              "grpc json: defaults shown, unset oneof left out");
        var sample = codec.Example("postix.test.TransferRequest");
        Check(GrpcError(() => codec.Encode(sample, "postix.test.TransferRequest")) == "" && sample.Contains("\"currency\": \"UZS\""), "grpc: example message is valid");

        // protoc cross-checks (when protoc is installed)
        var protoc = new[] { "/opt/homebrew/bin/protoc", "/usr/local/bin/protoc" }.FirstOrDefault(File.Exists);
        if (protoc != null)
        {
            var dir = Path.Combine(Path.GetTempPath(), "postix-grpc-" + Guid.NewGuid());
            Directory.CreateDirectory(dir);
            try
            {
                File.WriteAllText(Path.Combine(dir, "payments.proto"), PaymentsProto);
                byte[]? Protoc(string[] args, byte[]? input = null)
                {
                    var psi = new ProcessStartInfo(protoc) { WorkingDirectory = dir, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false };
                    foreach (var a in args) psi.ArgumentList.Add(a);
                    using var p = Process.Start(psi)!;
                    if (input != null) p.StandardInput.BaseStream.Write(input);
                    p.StandardInput.Close();
                    using var ms = new MemoryStream();
                    p.StandardOutput.BaseStream.CopyTo(ms);
                    p.WaitForExit();
                    return p.ExitCode == 0 ? ms.ToArray() : null;
                }
                Protoc(new[] { "--include_imports", "--descriptor_set_out=set.pb", "payments.proto" });
                var fromDesc = ProtoDescriptors.FromDescriptorSet(File.ReadAllBytes(Path.Combine(dir, "set.pb")));
                static List<string> Shape(ProtoSchema s) => s.Messages.Values.SelectMany(m => m.Fields.Select(f =>
                    $"{m.FullName}.{f.Name}={f.Number}:{f.KindName}:{f.TypeName}:{f.IsRepeated}:{f.Packed}:{f.JsonName}")).OrderBy(x => x, StringComparer.Ordinal).ToList();
                Check(Shape(fromDesc).SequenceEqual(Shape(schema)) && fromDesc.Methods.SequenceEqual(schema.Methods), "grpc: our .proto parser matches protoc's descriptors");
                var text = Protoc(new[] { "--decode=postix.test.TransferRequest", "payments.proto" }, codec.Encode(json, "postix.test.TransferRequest")) is { } t ? Encoding.UTF8.GetString(t) : "";
                Check(text.Contains("amount: 9007199254740993") && text.Contains("currency: USD") && text.Contains("big: 18446744073709551615") &&
                      text.Contains("delta: -3") && text.Contains("nanos: 123456789") && text.Contains("nums: 300"), "grpc: protoc reads what we write");
                var textIn = "from_card: \"P\" money { amount: -5 currency: UZS } tags: \"a\" raw: \"\\001\\002\" inner { nums: [1, 2] } by_id { key: 3 value { amount: 9 } }";
                var enc = Protoc(new[] { "--encode=postix.test.TransferRequest", "payments.proto" }, Encoding.UTF8.GetBytes(textIn));
                var j = enc == null ? (JsonElement?)null : Obj(codec.Decode(enc, "postix.test.TransferRequest"));
                Check(j is { } jo && Str(jo, "money", "amount") == "-5" && Str(jo, "raw") == "AQI=" && Str(jo, "byId", "3", "amount") == "9", "grpc: we read what protoc writes");
            }
            catch (Exception e) { Check(false, $"grpc: protoc cross-check ({e.Message})"); }
            finally { try { Directory.Delete(dir, true); } catch { } }
        }
        else Console.WriteLine("  (protoc not installed: skipped the protoc cross-checks)");

        // Addresses and framing
        Check(Grpc.Grpc.Target("localhost:50051") == new GrpcTarget("localhost", 50051, false) &&
              Grpc.Grpc.Target("grpcs://api.bank.test") == new GrpcTarget("api.bank.test", 443, true) &&
              Grpc.Grpc.Target("https://[::1]:8443/x") == new GrpcTarget("::1", 8443, true) &&
              GrpcError(() => Grpc.Grpc.Target("host:99999")).Length > 0, "grpc: server addresses");
        Check(Grpc.Grpc.Frame(new byte[] { 1, 2 }).SequenceEqual(new byte[] { 0, 0, 0, 0, 2, 1, 2 }), "grpc: message framing");
        Check(GrpcSpec.Messages("{\"a\":1}\n---\n{\"a\":2}\n---\n").Count == 2, "grpc: client-streaming messages split by ---");
        // Saved gRPC requests survive Postman export/import, in the Mac's format
        var c = new RequestCollection { Name = "Bank gRPC" };
        var g = new GrpcSpec { Url = "localhost:50551", Method = "postix.test.Payments/Transfer", Source = GrpcSource.protoFile, ProtoPath = "~/p.proto", Metadata = { new KV("x-trace", "1") }, Message = "{}", Timeout = 5 };
        c.Items.Add(Node.Request("Transfer", new RequestSpec { Method = "GRPC", Grpc = g }));
        try
        {
            var exported = Postman.ExportCollection(c);
            var back = Postman.Import(exported).Collection!;
            var bg = back.Items[0].Spec?.Grpc;
            Check(bg != null && back.Items[0].Spec!.Method == "GRPC" && Json.Write(bg, false) == Json.Write(g, false), "grpc: Postman export/import keeps the gRPC request");
            Check(exported.Contains("\"postixGrpc\"") && exported.Contains("\"protoFile\""), "grpc: same postixGrpc JSON as the Mac");
        }
        catch (Exception e) { Check(false, $"grpc: Postman round trip ({e.Message})"); }
    }

    // MARK: Live calls (the Java test server)

    public static int GrpcLive(string address, string? tlsAddress)
    {
        failures = 0;
        GrpcLiveRun(address, tlsAddress).GetAwaiter().GetResult();
        Console.WriteLine(failures == 0 ? "grpc-live: OK" : $"grpc-live: {failures} failed");
        return failures == 0 ? 0 : 1;
    }

    sealed record CallResult(GrpcCall.Finished? Status, List<(string Name, string Value)> Headers, List<string> Replies, string? Error);

    static async Task<CallResult> Call(ProtoSchema schema, GrpcTarget target, string path, IEnumerable<string> messages, (string, string)[]? meta = null)
    {
        var m = schema.Method(path);
        if (m == null) return new(null, new(), new(), $"no method {path}");
        var codec = new ProtoJson(schema);
        var box = new GrpcUpdates();
        using var call = new GrpcCall(target, path, meta ?? Array.Empty<(string, string)>(), 10);
        call.OnUpdate = box.Push;
        var list = messages.ToList();
        try
        {
            call.Start();
            for (var i = 0; i < list.Count; i++) call.Send(codec.Encode(list[i], m.Input), !m.ClientStreaming && i == list.Count - 1);
            if (m.ClientStreaming) call.CloseSend();
        }
        catch (Exception e) { return new(null, new(), new(), e.Message); }
        var headers = new List<(string, string)>();
        var replies = new List<string>();
        while (true)
        {
            GrpcCall.Update u;
            try { u = await box.Next(15); } catch { return new(null, headers, replies, "timeout"); }
            switch (u)
            {
                case GrpcCall.Headers h: headers = h.List; break;
                case GrpcCall.Message msg: replies.Add(TryText(() => codec.Decode(msg.Data, m.Output)) ?? "<undecodable>"); break;
                case GrpcCall.Finished f: return f.BeforeHeaders ? new(null, headers, replies, f.Text) : new(f, headers, replies, null);
            }
        }
    }

    static string? TryText(Func<string> f) { try { return f(); } catch { return null; } }

    static async Task GrpcLiveRun(string address, string? tlsAddress)
    {
        var schema = ProtoParser.Load("payments.proto", PaymentsProto);
        var plain = Grpc.Grpc.Target(address);
        var sw = Stopwatch.StartNew();
        var unary = await Call(schema, plain, "postix.test.Payments/Transfer",
            new[] { """{"fromCard":"8600","money":{"amount":"15000000000","currency":"UZS"},"tags":["a","b"],"meta":{"k":"v"},"at":"2026-12-17T10:00:00Z","inner":{"nums":[1,2,3]}}""" },
            new[] { ("x-trace", "t-77"), ("x-blob-bin", Convert.ToBase64String(new byte[] { 0, 1, 2, 255 })) });
        Console.WriteLine($"  unary call: {sw.ElapsedMilliseconds} ms");
        Check(unary.Status?.Ok == true, $"grpc live: unary OK ({unary.Status?.Name ?? unary.Error} {unary.Status?.Text})");
        var reply = unary.Replies.Count > 0 ? Obj(unary.Replies[0]) : Obj("{}");
        Check(Str(reply, "id") == "T-8600" && Str(reply, "status") == "approved" && Str(reply, "echo", "money", "amount") == "15000000000" &&
              Str(reply, "echo", "at") == "2026-12-17T10:00:00Z" && reply.TryGetProperty("echo", out var echo) && echo.GetProperty("inner").GetProperty("nums").GetArrayLength() == 3,
              "grpc live: the server read our message and we read its reply");
        Check(unary.Headers.Any(h => h.Name == "x-trace" && h.Value == "t-77") && unary.Headers.Any(h => h.Name == "x-blob-bin") &&
              unary.Status?.Trailers.Any(t => t.Name == "x-done" && t.Value == "yes") == true, "grpc live: metadata both ways, trailers");

        var fail = await Call(schema, plain, "postix.test.Payments/Fail", new[] { """{"fromCard":"1"}""" });
        Check(fail.Status?.Code == 7 && fail.Status.Text == "card blocked: проверьте карту", $"grpc live: error status and its (UTF-8) message: {fail.Status?.Text ?? fail.Error}");
        var stream = await Call(schema, plain, "postix.test.Payments/History", new[] { """{"count":250}""" });
        Check(stream.Status?.Ok == true && stream.Replies.Count == 250 && stream.Replies[^1].Contains("H250"), $"grpc live: server streaming ({stream.Replies.Count})");
        var big = Convert.ToBase64String(new byte[300_000]);
        var upload = await Call(schema, plain, "postix.test.Payments/Upload", Enumerable.Range(0, 5).Select(_ => $"{{\"data\":\"{big}\"}}"));
        Check(upload.Replies.FirstOrDefault()?.Contains("\"total\": \"1500000\"") == true && upload.Replies[0].Contains("\"chunks\": 5"), "grpc live: client streaming (1.5 MB)");
        var chat = await Call(schema, plain, "postix.test.Payments/Chat", new[] { """{"text":"hi"}""", """{"text":"привет"}""" });
        Check(chat.Replies.Count == 2 && chat.Replies[1].Contains("ПРИВЕТ"), "grpc live: bidirectional streaming");
        var ping = await Call(schema, plain, "postix.test.Payments/Ping", new[] { "{}" });
        Check(ping.Status?.Ok == true && ping.Replies.SequenceEqual(new[] { "{}" }), "grpc live: Empty in and out");
        try
        {
            var rs = await GrpcReflection.Schema(plain);
            Check(rs.Method("postix.test.Payments/Chat")?.ClientStreaming == true && rs.Messages["postix.test.TransferRequest"].Fields.Count == schema.Messages["postix.test.TransferRequest"].Fields.Count &&
                  rs.Messages.ContainsKey("google.protobuf.Timestamp"), "grpc live: reflection gives the services and types");
        }
        catch (Exception e) { Check(false, $"grpc live: reflection: {e.Message}"); }
        var down = await Call(schema, new GrpcTarget("127.0.0.1", 1, false), "postix.test.Payments/Ping", new[] { "{}" });
        Check(down.Error?.Contains("nothing answered") == true, $"grpc live: no server is explained: {down.Error}");
        if (tlsAddress != null)
        {
            var t = Grpc.Grpc.Target("grpcs://" + tlsAddress);
            var strict = await Call(schema, t, "postix.test.Payments/Ping", new[] { "{}" });
            Check(strict.Error?.Contains("TLS") == true, $"grpc live: self-signed certificate refused by default: {strict.Error ?? strict.Status?.Name}");
            var ok = await Call(schema, t with { Insecure = true }, "postix.test.Payments/Transfer", new[] { """{"fromCard":"tls"}""" });
            Check(ok.Status?.Ok == true && ok.Replies.FirstOrDefault()?.Contains("T-tls") == true, $"grpc live: TLS (ALPN h2) with insecure allowed ({ok.Status?.Name ?? ok.Error})");
            var wrong = await Call(schema, t with { Tls = false }, "postix.test.Payments/Ping", new[] { "{}" });
            Check(wrong.Status?.Ok != true, $"grpc live: plaintext to a TLS port fails ({wrong.Error ?? wrong.Status?.Text})");
        }
    }
}

public static partial class SelfTest
{
    /// The exception message, or "" when `a` didn't throw.
    static string GrpcError(Action a)
    {
        try { a(); return ""; } catch (Exception e) { return e.Message; }
    }
}
