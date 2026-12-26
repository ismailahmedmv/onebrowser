using System.Text.Json;

namespace OneBrowser.Core.Blocking;

/// <summary>
/// Switches that turn a fragile feature off for everyone without a new
/// release, like RemoteSwitches.kt on Android. They arrive in the
/// <c>switches</c> part of the onebrowser-lists manifest, which the app
/// already reads (ListUpdater), so they add no request, no account and no
/// identifier. A switch that isn't listed is on; a switch only ever turns a
/// feature off, never on against the person's own setting.
/// </summary>
public sealed class RemoteSwitches(string path)
{
    public const string PhishingWarnings = "phishingWarnings";
    /// <summary>The general "Block video ads" script (video-ads.js).</summary>
    public const string CookieBanners = "cookieBanners";
    public const string Fingerprint = "fingerprint";
    public const string VideoAds = "videoAds";
    /// <summary>The YouTube-only part of "Block video ads" (youtube.js).</summary>
    public const string YouTube = "youtube";

    private HashSet<string>? _off;
    private readonly Lock _lock = new();

    public bool IsOn(string name)
    {
        lock (_lock) return !(_off ??= Read()).Contains(name);
    }

    /// <summary>Replaces the stored switches with the manifest's; names mapped to false are off.</summary>
    public void Save(IReadOnlyDictionary<string, bool> switches)
    {
        var off = switches.Where(p => !p.Value).Select(p => p.Key).ToHashSet(StringComparer.Ordinal);
        lock (_lock)
        {
            _off = off;
            Settings.AtomicFile.Write(path, JsonSerializer.Serialize(off.Order(StringComparer.Ordinal).ToArray(), Settings.CoreJson.Default.StringArray));
        }
    }

    private HashSet<string> Read()
    {
        try
        {
            if (File.Exists(path) && JsonSerializer.Deserialize(File.ReadAllText(path), Settings.CoreJson.Default.StringArray) is { } names)
                return names.ToHashSet(StringComparer.Ordinal);
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException)
        {
        }
        return new HashSet<string>(StringComparer.Ordinal);
    }
}
