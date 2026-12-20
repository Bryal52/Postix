using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Postix.Core;

namespace Postix.UI;

/// Settings → Features in the window: icons for the switches and the note where a switched-off feature would be.
public static class FeatureUi
{
    public static string Icon(string id) => Feature.Get(id).Group switch
    {
        "Auth types" => Icons.Lock,
        "Network" => Icons.Web,
        _ => id switch
        {
            Feature.Grpc => Icons.Send, Feature.GenerateCode => Icons.Code, Feature.Scripts => Icons.Code, Feature.Visualizer => Icons.Eye,
            Feature.Search => Icons.Search, Feature.Compare => Icons.Copy, Feature.Examples => Icons.Example, Feature.MockServer => Icons.Server,
            Feature.Runner => Icons.Play, Feature.RunnerData => Icons.File, Feature.Docs => Icons.File, Feature.ForeignImport => Icons.Import,
            _ => Icons.Settings,
        },
    };

    /// "Turned off: <feature>" with a Turn On button. Data is kept; switching back brings it back.
    public static Control Off(string id, MainWindow? w = null)
    {
        var p = new StackPanel { Spacing = 10, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Name = "featureOff" };
        var icon = Kit.Icon(Icon(id), 28); icon.HorizontalAlignment = HorizontalAlignment.Center;
        icon.Res(PathIcon.ForegroundProperty, "TextTertiary");
        p.Children.Add(icon);
        p.Children.Add(new TextBlock { Text = "Turned off: " + Feature.Get(id).Title, FontSize = 14, FontWeight = FontWeight.SemiBold, HorizontalAlignment = HorizontalAlignment.Center });
        p.Children.Add(new TextBlock { Text = "Switch it on in Settings → Features. Nothing was deleted.", FontSize = 12, HorizontalAlignment = HorizontalAlignment.Center }
            .Res(TextBlock.ForegroundProperty, "TextSecondary"));
        var on = Kit.Button("Turn On", null, null, null, () => Feature.Set(id, true));
        on.HorizontalAlignment = HorizontalAlignment.Center;
        p.Children.Add(on);
        return p;
    }
}
