using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using Postix.Core;
using Postix.Core.Grpc;

namespace Postix.UI;

public static partial class UiCheck
{
    /// gRPC tab: new request, types from a .proto, method → example message, Invoke shows the messages, Offline holds it back.
    /// With POSTIX_GRPC_TEST=host:port (the Java test server running) the calls go to the real server.
    static void GrpcChecks(string dir)
    {
        var live = Environment.GetEnvironmentVariable("POSTIX_GRPC_TEST");
        foreach (var theme in new[] { "Light", "Dark" })
        {
            var (s, w, c, _) = FeatureWindow(theme);
            var t = s.NewGrpcTab(); Pump(4);
            Expect(t.Spec.IsGrpc && t.Spec.Method == "GRPC" && t.Name == "New gRPC Request", $"grpc: New gRPC Request opens a gRPC tab ({theme})");
            var gv = w.GetVisualDescendants().OfType<GrpcView>().FirstOrDefault();
            Expect(gv != null, "grpc: the tab shows the gRPC view");
            if (gv == null) { w.Close(); continue; }
            Expect(Texts(w).Contains("GRPC"), "grpc: the tab chip says GRPC");
            var session = gv.Session;
            var schema = ProtoParser.Load("payments.proto", Core.SelfTest.PaymentsProto);
            var g = t.Spec.Grpc!;
            g.Url = live ?? "localhost:50551";
            g.Source = GrpcSource.protoFile; g.ProtoPath = "~/protos/payments.proto";
            g.Metadata.Add(new KV("x-trace", "ui-1"));
            session.Schema = schema;
            session.SchemaKey = GrpcSession.Key(g, g.Url);
            session.SchemaStatus = "6 methods in 1 service · from payments.proto";
            g.Method = "postix.test.Payments/Transfer";
            s.Changed(t); s.Select(t); Pump(4);
            gv = w.GetVisualDescendants().OfType<GrpcView>().First();
            var example = gv.GetVisualDescendants().OfType<Button>().FirstOrDefault(b => b.Name == "grpcExample");
            example?.RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); Pump(2);
            Expect(g.Message.Contains("\"fromCard\"") && g.Message.Contains("\"currency\": \"UZS\""), "grpc: Example Message fills every field");
            Expect(Texts(w).Contains("Unary"), "grpc: the method's kind is shown");

            if (live != null)
            {
                void Wait(Func<bool> done) { for (var i = 0; i < 400 && !done(); i++) { Thread.Sleep(10); Pump(1); } Pump(2); }
                g.Message = """{"fromCard":"8600","money":{"amount":"500","currency":"USD"},"tags":["vip"]}""";
                gv.Invoke();
                Wait(() => !session.Running && session.Exchange?.StatusCode != null);
                var ex = session.Exchange;
                Expect(ex?.StatusCode == 0 && ex.Items.Count == 2 && ex.Items[1].Json.Contains("\"id\": \"T-8600\"") &&
                       ex.Headers.Any(h => h.Name == "x-trace" && h.Value == "ui-1") && ex.Trailers.Any(h => h.Name == "x-done"),
                       $"grpc: Invoke against the real server ({ex?.StatusName ?? ex?.Error})");
                Expect(Texts(w).Contains("OK") && Texts(w).Contains("Sent") && Texts(w).Contains("Received"), "grpc: status and messages shown");
                Shot(w, dir, $"60-grpc-{theme.ToLowerInvariant()}");
                g.Method = "postix.test.Payments/Fail";
                gv.Invoke();
                Wait(() => !session.Running && session.Exchange?.StatusCode != null);
                Expect(session.Exchange?.StatusCode == 7 && session.Exchange.StatusMessage.Contains("card blocked"), "grpc: error status shown");
                Expect(Texts(w).Contains("7 PERMISSION_DENIED"), "grpc: error pill");
                Shot(w, dir, $"61-grpc-error-{theme.ToLowerInvariant()}");
                // Bidirectional: open, send more, end
                g.Method = "postix.test.Payments/Chat";
                g.Message = """{"text":"one"}""";
                gv.Invoke();
                Wait(() => session.StreamOpen && session.Exchange?.Items.Count >= 2);
                session.SendMore("""{"text":"two"}""");
                Wait(() => session.Exchange?.Items.Count >= 4);
                session.EndStream();
                Wait(() => !session.Running);
                Expect(session.Exchange?.Items.Select(i => i.Outgoing).SequenceEqual(new[] { true, false, true, false }) == true &&
                       session.Exchange.Items[^1].Json.Contains("TWO") && session.Exchange.StatusCode == 0, "grpc: bidirectional stream: send more, end stream");
                // Reflection
                var fresh = new GrpcSession();
                var r = g.Copy(); r.Source = GrpcSource.reflection;
                var task = fresh.LoadSchema(r, live, new());
                Wait(() => task.IsCompleted);
                Expect(fresh.Schema?.Method("postix.test.Payments/Chat") != null && fresh.SchemaStatus.Contains("server reflection"), $"grpc: Load Types by reflection ({fresh.SchemaError ?? fresh.SchemaStatus})");
                g.Method = "postix.test.Payments/Transfer";
            }
            else
            {
                session.Exchange = new GrpcExchange
                {
                    Method = g.Method, StatusCode = 0, DurationMs = 42,
                    Items = { new(true, "{\n  \"fromCard\": \"8600\"\n}", 6), new(false, "{\n  \"id\": \"T-8600\",\n  \"status\": \"approved\"\n}", 18) },
                    Headers = { ("content-type", "application/grpc"), ("x-trace", "ui-1") },
                    Trailers = { ("grpc-status", "0"), ("x-done", "yes") },
                };
                s.Select(t); Pump(4);
                Shot(w, dir, $"60-grpc-{theme.ToLowerInvariant()}");
            }

            // Offline holds back a call to the internet and says how to switch
            NetworkMode.IsOnline = false;
            g.Url = "grpcs://api.bank.example";
            s.Select(t); Pump(3);
            gv = w.GetVisualDescendants().OfType<GrpcView>().First();
            gv.Invoke();
            for (var i = 0; i < 100 && (session.Running || session.Exchange?.Error == null); i++) { Thread.Sleep(10); Pump(1); }
            Pump(3);
            Expect(NetworkMode.IsOfflineBlock(session.Exchange?.Error), $"grpc: Offline holds back a call to the internet ({session.Exchange?.Error})");
            Expect(Texts(w).Any(x => x.Contains("offline", StringComparison.OrdinalIgnoreCase)), "grpc: the offline panel is shown");
            Shot(w, dir, $"62-grpc-offline-{theme.ToLowerInvariant()}");
            NetworkMode.IsOnline = true;

            // A gRPC request saved in a collection
            var n = s.NewGrpcRequest(c, null); Pump(3);
            Expect(n.Spec?.IsGrpc == true && s.Selected?.NodeId == n.Id && w.GetVisualDescendants().OfType<GrpcView>().Any(), "grpc: New gRPC Request in a collection");
            w.Close(); Pump(2);
        }
    }
}
