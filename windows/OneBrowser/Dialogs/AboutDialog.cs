using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace OneBrowser;

/// <summary>Version, privacy policy, open-source licenses and filter-list credits.</summary>
internal static class AboutDialog
{
    public static async Task ShowAsync(XamlRoot root, Services services)
    {
        var panel = Ui.Stack();
        // The fourth part is the build: 0.3.0.1 is 0.3.0 (1).
        var number = typeof(AboutDialog).Assembly.GetName().Version;
        var version = number == null ? "" : $"{number.ToString(3)} ({number.Revision})";
        var engine = "";
        try { if (services.Network.Host != null) engine = await services.Network.Host.VersionAsync(); }
        catch (Core.Network.EngineException) { }
        panel.Children.Add(new TextBlock { Text = $"One Browser {version}", Style = (Style)Application.Current.Resources["SubtitleTextBlockStyle"] });
        panel.Children.Add(Ui.Note($"Network engine {engine}. Pages are shown by Microsoft Edge WebView2."));
        panel.Children.Add(Ui.Note("One Browser collects no data about you. Nothing you browse is sent to us; country profiles use servers you add yourself. Microsoft SmartScreen (on unless you turn it off in Settings) sends the sites you open to Microsoft to check them. One Browser sends no crash reports itself; if it crashes, Windows may tell Microsoft, depending on your diagnostic data setting, and the developer sees only a summary."));
        panel.Children.Add(Ui.Note("Ad and tracker blocking uses EasyList and EasyPrivacy by The EasyList authors (https://easylist.to), under the Creative Commons Attribution-ShareAlike 3.0 license."));
        panel.Children.Add(Ui.Note("Tor comes from The Tor Project (https://www.torproject.org) under the BSD 3-Clause license. Tor is a trademark of The Tor Project. One Browser is not endorsed or sponsored by, or affiliated with, the Tor Project."));

        panel.Children.Add(Ui.Heading("Privacy policy"));
        panel.Children.Add(Text(Read("privacy-policy.md") ?? "The privacy policy is missing from this build."));

        panel.Children.Add(Ui.Heading("Open-source licenses"));
        foreach (var (name, license, text) in Licenses())
        {
            var expander = new Expander { Header = $"{name} ({license})", HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch };
            expander.Content = Text(text);
            panel.Children.Add(expander);
        }
        await Ui.Dialog(root, "About One Browser", panel).ShowAsync();
    }

    private static TextBlock Text(string text) => new() { Text = text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, FontSize = 12 };

    private static string? Read(string name)
    {
        var path = Path.Combine(Services.LegalFolder, name);
        return File.Exists(path) ? File.ReadAllText(path) : null;
    }

    /// <summary>
    /// Reads legal/app/licenses.json, shared with the other apps, keeping the
    /// items whose "platforms" include "windows". A file that doesn't name
    /// Windows anywhere yet (older builds of the list) is shown whole.
    /// </summary>
    private static IEnumerable<(string Name, string License, string Text)> Licenses()
    {
        var json = Read("licenses.json");
        if (json == null) yield break;
        JsonObject? root;
        try { root = JsonNode.Parse(json) as JsonObject; }
        catch (System.Text.Json.JsonException) { yield break; }
        var texts = root?["texts"] as JsonObject;
        if (root?["items"] is not JsonArray items) yield break;
        var all = items.OfType<JsonObject>().ToList();
        static bool ForWindows(JsonObject item) =>
            item["platforms"] is JsonArray p && p.Any(x => x is JsonValue v && v.TryGetValue<string>(out var s) && s == "windows");
        if (all.Any(ForWindows)) all = all.Where(ForWindows).ToList();
        foreach (var item in all)
        {
            var name = (string?)item["name"] ?? "";
            var license = (string?)item["license"] ?? "";
            var textKey = (string?)item["text"] ?? license;
            var text = texts?[textKey] is JsonNode t ? (string?)t ?? "" : "";
            yield return (name, license, text);
        }
    }
}
