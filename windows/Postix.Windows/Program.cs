using Avalonia;

namespace Postix;

static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        if (args.Contains("--selftest")) return Core.SelfTest.Run().GetAwaiter().GetResult();
        if (args.Length >= 2 && args[0] == "--ui-check") return UI.UiCheck.Run(args[1]);
        BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);
        return 0;
    }

    public static AppBuilder BuildAvaloniaApp() =>
        AppBuilder.Configure<App>().UsePlatformDetect().WithInterFont().LogToTrace();
}
