using Avalonia.Controls;
using Avalonia.VisualTree;
using Postix.Core;

namespace Postix.UI;

public static partial class UiCheck
{
    /// Settings → Features: every function listed by group (on by default); switching one off hides its entry points.
    static void FeatureFlagChecks(string dir)
    {
        var saved = Feature.Store;
        Feature.Store = new Dictionary<string, bool>();
        try
        {
            foreach (var theme in new[] { "Light", "Dark" })
            {
                var (s, w, c, pay) = FeatureWindow(theme);
                var fw = new FeaturesWindow(s, w);
                fw.Show(); Pump(6);
                Expect(fw.Switches.Count == 3 + Feature.All.Length && fw.FlagSwitches.Count == Feature.All.Length, $"flags ui: Features lists 3 security + {Feature.All.Length} switches ({fw.Switches.Count})");
                Expect(fw.FlagSwitches.Values.All(x => x.IsChecked == true), $"flags ui: the function switches are on ({theme})");
                Expect(Feature.Groups.All(g => Texts(fw).Contains(g.ToUpperInvariant())), "flags ui: every group is shown");
                Shot(fw, dir, $"63-feature-flags-{theme.ToLowerInvariant()}");
                if (fw.GetVisualDescendants().OfType<ScrollViewer>().FirstOrDefault() is { } sv) { sv.Offset = new Avalonia.Vector(0, 100000); Pump(4); Shot(fw, dir, $"63-feature-flags-bottom-{theme.ToLowerInvariant()}"); }

                // A switch in the window changes the feature; Certificates & Proxy off hides its section
                // The name shows twice while on (section tab + its switch row), once while off (just the row)
                Expect(Texts(fw).Count(t => t == "Certificates & Proxy") == 2, "flags ui: Certificates & Proxy section while on");
                fw.FlagSwitches[Feature.CertificatesProxy].IsChecked = false; Pump(3);
                Expect(!Feature.IsOn(Feature.CertificatesProxy) && Texts(fw).Count(t => t == "Certificates & Proxy") == 1, "flags ui: Certificates & Proxy off → its settings section hidden");
                fw.FlagSwitches[Feature.CertificatesProxy].IsChecked = true; Pump(3);
                fw.Close();

                // gRPC off: not in the "+" menu, Ctrl+Shift+G and the collection menu; an open gRPC tab shows the note
                var grpcTab = s.NewGrpcTab(); Pump(3);
                Feature.Set(Feature.Grpc, false); Pump(4);
                Expect(Texts(new NewTabMenu(s, () => { })).Contains("HTTP Request") && !Texts(new NewTabMenu(s, () => { })).Contains("gRPC Request"), "flags ui: gRPC off → not in the + menu");
                Expect(w.GetVisualDescendants().Any(v => v.Name == "featureOff") && Texts(w).Contains("Turned off: gRPC requests"), "flags ui: an open gRPC tab shows \"Turned off\"");
                if (theme == "Dark") Shot(w, dir, "63-feature-off-grpc-dark"); else Shot(w, dir, "63-feature-off-grpc-light");
                Expect(grpcTab.Spec.Grpc != null, "flags ui: the gRPC request is kept while off");
                Feature.Set(Feature.Grpc, true); Pump(4);
                Expect(w.GetVisualDescendants().OfType<GrpcView>().Any(), "flags ui: gRPC on again → the tab is back");

                // Search off: Ctrl+K does nothing
                Feature.Set(Feature.Search, false); Pump(2);
                w.KeyBindings.First(k => k.Gesture?.Key == Avalonia.Input.Key.K).Command?.Execute(null); Pump(3);
                Expect(w.SearchView == null, "flags ui: search off → Ctrl+K opens nothing");
                Feature.Set(Feature.Search, true); Pump(2);

                // Scripts and Docs tabs hidden; auth types off hidden from the picker
                s.OpenRequest(c, pay); Pump(4);
                Feature.Set(Feature.Scripts, false); Feature.Set(Feature.Docs, false); Feature.Set(Feature.AuthJwt, false); Pump(4);
                var rv = w.GetVisualDescendants().OfType<RequestView>().FirstOrDefault();
                Expect(rv != null && !Texts(rv).Contains("Scripts") && !Texts(rv).Contains("Docs") && Texts(rv).Contains("Params"), "flags ui: Scripts and Docs tabs hidden");
                rv?.ShowSection("Authorization"); Pump(3);
                var picker = w.GetVisualDescendants().OfType<ComboBox>().FirstOrDefault(x => x.Name == "authType");
                var items = picker?.ItemsSource?.Cast<object>().Select(x => x.ToString()).ToList() ?? new();
                Expect(items.Count > 0 && !items.Contains(Auth.Title(AuthType.jwt)) && items.Contains(Auth.Title(AuthType.bearer)), "flags ui: JWT off → hidden from the auth picker: " + string.Join(", ", items));
                Feature.Set(Feature.Scripts, true); Feature.Set(Feature.Docs, true); Feature.Set(Feature.AuthJwt, true); Pump(3);

                // Mock server off: Start does nothing; bug button and Online/Offline pill hidden
                Feature.Set(Feature.MockServer, false); Pump(2);
                s.StartMockServer(c.Id); Pump(2);
                Expect(!(s.MockSessions.TryGetValue(c.Id, out var m) && m.Running), "flags ui: mock server off → Start does nothing");
                Feature.Set(Feature.MockServer, true);
                Feature.Set(Feature.BugReport, false); Feature.Set(Feature.NetworkMode, false); Pump(4);
                Expect(!w.Bug.IsVisible && !w.GetVisualDescendants().OfType<NetworkModePill>().Any(p => p.IsEffectivelyVisible), "flags ui: bug button and Online/Offline switch hidden");
                Feature.Set(Feature.BugReport, true); Feature.Set(Feature.NetworkMode, true); Pump(4);
                Expect(w.Bug.IsVisible, "flags ui: bug button back");
                s.StopAllMockServers();
                w.Close();
            }
        }
        finally { Feature.Store = saved; }
    }
}
