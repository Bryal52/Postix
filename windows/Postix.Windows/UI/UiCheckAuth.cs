using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using Postix.Core;

namespace Postix.UI;

public static partial class UiCheck
{
    /// JWT Bearer and NTLM forms; the Collection Runner with a CSV data file.
    static void AuthDataChecks(string dir)
    {
        foreach (var theme in new[] { "Light", "Dark" })
        {
            var dark = theme == "Dark";
            var (s, w, c, pay) = FeatureWindow(theme);
            s.OpenRequest(c, pay);
            var t = s.Selected!;
            t.Spec.Auth = new Auth { Type = AuthType.jwt, JwtSecret = "s3cret", JwtPayload = "{\n  \"sub\": \"{{token}}\"\n}" };
            w.CurrentRequestView!.ShowSection("Authorization"); Pump(4);
            Expect(Texts(w).Contains("Algorithm") && Texts(w).Contains("Payload") && Texts(w).Any(x => x.StartsWith("Add \"iat\"")), $"jwt: form ({theme})");
            var preview = w.GetVisualDescendants().OfType<Button>().FirstOrDefault(b => b.Name == "jwtPreviewButton");
            preview?.RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); Pump(2);
            var token = w.GetVisualDescendants().OfType<SelectableTextBlock>().FirstOrDefault(x => x.Name == "jwtPreview")?.Text ?? "";
            Expect(token.Split('.').Length == 3 && token.StartsWith("eyJ"), "jwt: Preview Token signs with the filled values: " + token[..Math.Min(20, token.Length)]);
            Shot(w, dir, $"34-jwt-{theme.ToLowerInvariant()}");
            if (!dark)
            {
                t.Spec.Auth = new Auth { Type = AuthType.jwt, JwtAlgorithm = "RS256" };
                w.CurrentRequestView!.ShowSection("Authorization"); Pump(3);
                Expect(Texts(w).Contains("Private key (PEM)"), "jwt: RS256 asks for a private key");
            }
            t.Spec.Auth = new Auth { Type = AuthType.ntlm, Username = "alice", NtlmDomain = "CORP" };
            w.CurrentRequestView!.ShowSection("Authorization"); Pump(3);
            Expect(Texts(w).Contains("Domain") && Texts(w).Contains("Workstation"), "ntlm: form");
            Shot(w, dir, $"35-ntlm-{theme.ToLowerInvariant()}");

            // Runner with a data file: preview, iterations from the rows
            var csv = Path.Combine(Path.GetTempPath(), "postix-ui-data-" + Guid.NewGuid().ToString("N") + ".csv");
            File.WriteAllText(csv, "card,amount\n8600 1111,100\n8600 2222,200\n8600 3333,300\n8600 4444,400\n");
            try
            {
                s.OpenSpecial(TabKind.Runner, c.Id, "Run · " + c.Name); Pump(4);
                var runner = w.GetVisualDescendants().OfType<RunnerView>().FirstOrDefault();
                runner?.LoadData(csv); Pump(3);
                var iterations = runner?.GetVisualDescendants().OfType<NumericUpDown>().FirstOrDefault();
                Expect(runner?.Data?.Rows.Count == 4 && iterations?.Value == 4 && Texts(w).Contains("8600 2222") && Texts(w).Contains("… and 1 more"),
                    $"runner: data file preview, iterations = rows ({theme})");
                Shot(w, dir, $"36-runner-data-{theme.ToLowerInvariant()}");
            }
            finally { File.Delete(csv); }
            w.Close(); Pump(2);
        }
    }
}
