using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Postix.Core;

namespace Postix.UI;

/// Windows Hello (face, fingerprint or the Windows PIN) for the app lock. Replaced in the UI check.
public static class WindowsHello
{
    public static Func<Window, string, Task<(bool ok, string? message)>> Authenticate = Verify;

    public static string Name => "Windows Hello";

    static async Task<(bool, string?)> Verify(Window owner, string reason)
    {
        if (!OperatingSystem.IsWindowsVersionAtLeast(10, 0, 17763)) return (false, "Windows Hello needs Windows 10 or later");
        try
        {
            var available = await Windows.Security.Credentials.UI.UserConsentVerifier.CheckAvailabilityAsync();
            if (available != Windows.Security.Credentials.UI.UserConsentVerifierAvailability.Available)
                return (false, "Windows Hello isn't set up on this PC (Settings → Accounts → Sign-in options)");
            var hwnd = owner.TryGetPlatformHandle()?.Handle ?? 0;
            var r = await Windows.Security.Credentials.UI.UserConsentVerifierInterop.RequestVerificationForWindowAsync(hwnd, "Postix: " + reason);
            return r switch
            {
                Windows.Security.Credentials.UI.UserConsentVerificationResult.Verified => (true, null),
                Windows.Security.Credentials.UI.UserConsentVerificationResult.Canceled => (false, null),
                var other => (false, "Windows Hello: " + other),
            };
        }
        catch (Exception e) { Log.Error("app", "Windows Hello failed: " + e.GetType().Name); return (false, "Windows Hello could not be used: " + e.Message); }
    }
}

/// What the window shows while Postix is locked: nothing of the workspace.
public sealed class LockScreen : Border
{
    readonly TextBlock message = new() { FontSize = 12, HorizontalAlignment = HorizontalAlignment.Center, IsVisible = false, TextWrapping = TextWrapping.Wrap, MaxWidth = 420, TextAlignment = TextAlignment.Center };
    public Button UnlockButton { get; }

    public LockScreen(Func<Task> unlock)
    {
        this.Res(BackgroundProperty, "Page");
        message.Res(TextBlock.ForegroundProperty, "Red");
        var stack = new StackPanel { Spacing = 12, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        var icon = new PathIcon { Data = Geometry.Parse(Icons.Lock), Width = 34, Height = 34, HorizontalAlignment = HorizontalAlignment.Center };
        icon.Res(PathIcon.ForegroundProperty, "Accent");
        stack.Children.Add(icon);
        stack.Children.Add(new TextBlock { Text = "Postix is locked", FontSize = 18, FontWeight = FontWeight.SemiBold, HorizontalAlignment = HorizontalAlignment.Center }.Res(TextBlock.ForegroundProperty, "Text"));
        stack.Children.Add(new TextBlock { Text = "Your collections, environments and history are encrypted on this PC.", FontSize = 12.5, HorizontalAlignment = HorizontalAlignment.Center }.Res(TextBlock.ForegroundProperty, "TextSecondary"));
        UnlockButton = Kit.Button("Unlock with " + WindowsHello.Name, Icons.Lock, "primary", click: () => _ = unlock());
        UnlockButton.HorizontalAlignment = HorizontalAlignment.Center;
        UnlockButton.Margin = new Thickness(0, 4, 0, 0);
        UnlockButton.IsDefault = true;
        stack.Children.Add(UnlockButton);
        stack.Children.Add(message);
        Child = stack;
    }

    public void Show(string? text) { message.Text = text; message.IsVisible = !string.IsNullOrEmpty(text); }
}
