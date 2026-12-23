using Avalonia;

namespace Postix;

static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        // The older tests reach fake hosts: they run Online. The Online/Offline tests switch on their own.
        // gRPC only, and live calls to a running test server: --grpc-live host:port [tls-host:port]
        if (args.Contains("--selftest-grpc")) return Core.SelfTest.GrpcOnly();
        if (Array.IndexOf(args, "--grpc-live") is var gl and >= 0 && gl + 1 < args.Length)
            return Core.SelfTest.GrpcLive(args[gl + 1], gl + 2 < args.Length ? args[gl + 2] : null);
        if (args.Contains("--selftest")) { Core.NetworkMode.IsOnline = true; return Core.SelfTest.Run().GetAwaiter().GetResult(); }
        if (args.Length >= 2 && args[0] == "--ui-check") { Core.NetworkMode.IsOnline = true; return UI.UiCheck.Run(args[1]); }
        if (args.Contains("--native-check")) return UI.NativeCheck.Run(BuildAvaloniaApp());
        BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);
        return 0;
    }

    public static AppBuilder BuildAvaloniaApp() =>
        AppBuilder.Configure<App>().UsePlatformDetect().WithInterFont().LogToTrace();
}
