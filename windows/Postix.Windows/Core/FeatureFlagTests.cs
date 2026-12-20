namespace Postix.Core;

/// Settings → Features switches: all on by default, kept, and a switched-off feature does no work (as on the Mac).
public static partial class SelfTest
{
    static async Task FeatureFlagTests(string b)
    {
        var saved = Feature.Store;
        Feature.Store = new Dictionary<string, bool>();
        try
        {
            Check(Feature.All.All(f => Feature.IsOn(f.Id)), "flags: every feature is on by default");
            Check(Feature.All.Select(f => f.Id).Distinct().Count() == 22 && Feature.All.Length == 22, "flags: 22 unique ids");
            Check(Feature.Groups.All(g => Feature.All.Any(f => f.Group == g)), "flags: every group has features");
            var ids = new[] { "grpc", "generateCode", "scripts", "visualizer", "auth.oauth2", "auth.jwt", "auth.ntlm", "auth.digest", "auth.aws", "search", "compare",
                              "examples", "mockServer", "runner", "runnerData", "flows", "docs", "foreignImport", "cookieJar", "bugReport", "networkMode", "certificatesProxy" };
            Check(ids.SequenceEqual(Feature.All.Select(f => f.Id)), "flags: the same ids as on the Mac");
            Feature.Set(Feature.Grpc, false);
            Check(!Feature.IsOn(Feature.Grpc) && Feature.Store["grpc"] == false, "flags: a switch is kept");
            var json = Json.Write(new AppSettings { Flags = Feature.Store });
            Check(Json.Read<AppSettings>(json)?.Flags["grpc"] == false, "flags: saved with the app settings");
            Feature.Set(Feature.Grpc, true);
            Check(Feature.IsOn(Feature.Grpc) && !Feature.Store.ContainsKey("grpc"), "flags: switched back on");

            var store = new VariableStore();
            // Scripts off: kept but not run (the request is still sent)
            var spec = new RequestSpec { Url = b + "/echo" };
            var script = new Scripts { Pre = "pm.variables.set('ran', 'yes')", Post = "pm.test('t', () => {});" };
            var ex = await RequestRunner.Run(new RunInput { Spec = spec, Scripts = { script } }, store, default);
            Check(ex.Tests.Count == 1, "flags: scripts run while on");
            Feature.Set(Feature.Scripts, false);
            ex = await RequestRunner.Run(new RunInput { Spec = spec, Scripts = { script } }, store, default);
            Check(ex.Tests.Count == 0 && !ex.Locals.ContainsKey("ran") && ex.Response?.Status == 200, "flags: scripts off → not run, request still sent");
            Feature.Set(Feature.Scripts, true);

            // Auth type off: refused with a note, never sent without auth
            var jwt = new RequestSpec { Url = b + "/echo" };
            jwt.Auth.Type = AuthType.jwt; jwt.Auth.JwtSecret = "s";
            Feature.Set(Feature.AuthJwt, false);
            ex = await RequestRunner.Run(new RunInput { Spec = jwt }, store, default);
            Check(ex.Response == null && ex.Error?.Contains("JWT Bearer") == true && ex.Error.Contains("turned off in Settings → Features"), "flags: auth type off → refused: " + ex.Error);
            Check(Feature.AuthRefusal(AuthType.bearer) == null && Feature.AuthRefusal(AuthType.jwt) != null, "flags: only switchable auth types are refused");
            Feature.Set(Feature.AuthJwt, true);
            ex = await RequestRunner.Run(new RunInput { Spec = jwt }, store, default);
            Check(ex.Response?.Status == 200, "flags: auth type on again → sent");

            // Cookie jar off: nothing written
            var dir = Path.Combine(Path.GetTempPath(), "postix-flags-" + Guid.NewGuid());
            Directory.CreateDirectory(dir);
            try
            {
                var file = Path.Combine(dir, "cookies.json");
                var box = new AesFileBox(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
                Feature.Set(Feature.CookieJar, false);
                await RequestRunner.Run(new RunInput { Spec = new RequestSpec { Url = b + "/setcookie" }, Cookies = new CookieJar(file, box, () => false) }, store, default);
                Check(!File.Exists(file), "flags: cookie jar off → no cookies.json written");
                Feature.Set(Feature.CookieJar, true);
                var jar = new CookieJar(file, box, () => false);
                await RequestRunner.Run(new RunInput { Spec = new RequestSpec { Url = b + "/setcookie" }, Cookies = jar }, store, default);
                Check(jar.Header(new Uri(b + "/")) == "sid=s1", "flags: cookie jar on → cookie kept");
            }
            finally { try { Directory.Delete(dir, true); } catch { } }

            // Runner data off: the row is ignored
            var data = new RequestSpec { Url = b + "/echo?card={{card}}" };
            var row = new Dictionary<string, string> { ["card"] = "8600" };
            ex = await RequestRunner.Run(new RunInput { Spec = data, Data = row }, store, default);
            Check(ex.Sent?.Url.Contains("card=8600") == true, "flags: data row used while on");
            Feature.Set(Feature.RunnerData, false);
            ex = await RequestRunner.Run(new RunInput { Spec = data, Data = row }, store, default);
            Check(ex.Sent?.Url.Contains("8600") != true, "flags: runner data off → row ignored");
            Feature.Set(Feature.RunnerData, true);

            // Online / Offline off: always online
            var was = NetworkMode.IsOnline;
            try
            {
                NetworkMode.IsOnline = false;
                Check(NetworkMode.BlockReason("api.example.com") != null, "flags: Offline blocks outside hosts");
                Feature.Set(Feature.NetworkMode, false);
                Check(NetworkMode.BlockReason("api.example.com") == null, "flags: mode off → Postix works online");
                Feature.Set(Feature.NetworkMode, true);
            }
            finally { NetworkMode.IsOnline = was; }
        }
        finally { Feature.Store = saved; }
    }
}
