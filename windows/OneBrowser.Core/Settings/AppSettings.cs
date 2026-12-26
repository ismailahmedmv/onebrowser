using System.Text.Json;
using System.Text.Json.Serialization;
using OneBrowser.Core.Browsing;

namespace OneBrowser.Core.Settings;

/// <summary>
/// The user's browsing settings, kept as JSON in the app's own data folder.
/// Defaults match the phone apps: everything on, DuckDuckGo for search.
/// </summary>
public sealed class AppSettings
{
    public string SearchEngineKey { get; set; } = SearchEngine.DuckDuckGo.Key;
    public bool BlockTrackers { get; set; } = true;
    public bool BlockPopups { get; set; } = true;
    public bool CleanTrackingLinks { get; set; } = true;
    public bool HttpsOnly { get; set; } = true;
    /// <summary>Known phishing and malware sites show a warning first.</summary>
    public bool WarnDangerousSites { get; set; } = true;
    /// <summary>Answers cookie pop-ups with "reject" and hides the rest (cookie-banners.js).</summary>
    public bool BlockCookieBanners { get; set; } = true;
    /// <summary>Small per-site changes to canvas and audio read-backs (fingerprint.js).</summary>
    public bool FingerprintProtection { get; set; } = true;
    /// <summary>Private tabs lock after 5 minutes in the background; Windows Hello unlocks them.</summary>
    public bool LockPrivateTabs { get; set; }
    /// <summary>Normal tabs come back when One Browser starts (never private ones).</summary>
    public bool RestoreTabs { get; set; } = true;
    /// <summary>A private tab, or one going out through Tor, a proxy or a server, asks before a link opens another app (which goes online directly).</summary>
    public bool AskBeforeOtherApps { get; set; } = true;
    /// <summary>"Block video ads": removes ads from video players on websites (tools/pagescripts).</summary>
    public bool BlockVideoAds { get; set; } = true;
    /// <summary>WebView2's Microsoft Defender SmartScreen check, which sends addresses to Microsoft. On by default.</summary>
    public bool SmartScreen { get; set; } = true;
    /// <summary>"Always open new tabs as private".</summary>
    public bool AlwaysPrivate { get; set; }
    /// <summary>Clear history and site data of normal tabs when the app closes.</summary>
    public bool ClearOnExit { get; set; }
    /// <summary>Sites where the user turned Shields off, as hosts without "www.".</summary>
    public SortedSet<string> ShieldsDownSites { get; set; } = new(StringComparer.Ordinal);
    /// <summary>Sites allowed to open pop-ups.</summary>
    public SortedSet<string> PopupSites { get; set; } = new(StringComparer.Ordinal);
    public long TotalBlocked { get; set; }

    [JsonIgnore]
    public SearchEngine SearchEngine
    {
        get => SearchEngine.FromKey(SearchEngineKey);
        set => SearchEngineKey = value.Key;
    }

    [JsonIgnore] public string? FilePath { get; private set; }

    public bool ShieldsUp(string? host) => host == null || !ShieldsDownSites.Contains(Site.Normalized(host));

    public void SetShields(bool up, string host)
    {
        var site = Site.Normalized(host);
        if (up) ShieldsDownSites.Remove(site); else ShieldsDownSites.Add(site);
        Save();
    }

    public bool PopupsAllowed(string? host) => host != null && PopupSites.Contains(Site.Normalized(host));

    public void SetPopupsAllowed(bool allowed, string host)
    {
        var site = Site.Normalized(host);
        if (allowed) PopupSites.Add(site); else PopupSites.Remove(site);
        Save();
    }

    public static AppSettings Load(string path)
    {
        AppSettings settings;
        try
        {
            settings = File.Exists(path)
                ? JsonSerializer.Deserialize(File.ReadAllText(path), CoreJson.Default.AppSettings) ?? new AppSettings()
                : new AppSettings();
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException)
        {
            settings = new AppSettings();
        }
        settings.FilePath = path;
        return settings;
    }

    public void Save()
    {
        if (FilePath == null) return;
        AtomicFile.Write(FilePath, JsonSerializer.Serialize(this, CoreJson.Default.AppSettings));
    }
}

/// <summary>Writes a file through a temporary copy, so a crash never leaves half a file.</summary>
public static class AtomicFile
{
    public static void Write(string path, string text)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temp = path + ".tmp";
        File.WriteAllText(temp, text);
        File.Move(temp, path, overwrite: true);
    }
}

[JsonSourceGenerationOptions(WriteIndented = true, PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase)]
[JsonSerializable(typeof(AppSettings))]
[JsonSerializable(typeof(string[]))]
internal partial class CoreJson : JsonSerializerContext;
