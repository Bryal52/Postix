using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using Avalonia.Styling;

namespace Postix;

public partial class App : Application
{
    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            // Online/Offline as the user left it (encrypted settings file); Offline the first time.
            UI.NetworkModeController.Shared = new UI.NetworkModeController(Core.AppSettingsStore.ForApp());
            var state = new UI.AppState();
            state.Load();
            // Cookies kept between launches, sealed like the other data files when "Encrypt data files" is on
            Core.CookieJar.Shared = new Core.CookieJar(System.IO.Path.Combine(state.DataDir, "cookies.json"), Core.Paths.DefaultBox(state.DataDir), () => state.Settings.EncryptFiles);
            ApplyTheme(state.Settings.Theme);
            desktop.MainWindow = new UI.MainWindow(state);
            desktop.ShutdownRequested += (_, _) => state.SaveNow();
        }
        base.OnFrameworkInitializationCompleted();
    }

    public static void ApplyTheme(string theme)
    {
        if (Current == null) return;
        Current.RequestedThemeVariant = theme switch { "Light" => ThemeVariant.Light, "Dark" => ThemeVariant.Dark, _ => ThemeVariant.Default };
    }
}
