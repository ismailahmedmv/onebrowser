namespace OneBrowser;

/// <summary>
/// Windows doesn't let an app make itself the default browser: it opens
/// Default apps, on One Browser's own page where Windows supports that.
/// </summary>
internal static class DefaultBrowser
{
    public static async Task OpenWindowsSettingsAsync()
    {
        var page = "ms-settings:defaultapps";
        try
        {
            // Packaged (Store) app: straight to its own entry.
            page += "?registeredAUMID=" + Uri.EscapeDataString(Windows.ApplicationModel.Package.Current.Id.FamilyName + "!App");
        }
        catch (InvalidOperationException)
        {
            // The portable zip has no package identity, and no web link registration either.
        }
        await Windows.System.Launcher.LaunchUriAsync(new Uri(page));
    }
}
