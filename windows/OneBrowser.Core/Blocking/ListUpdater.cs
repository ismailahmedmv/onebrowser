using System.Security.Cryptography;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace OneBrowser.Core.Blocking;

/// <summary>
/// Keeps the block lists and the phishing list fresh, like ListUpdater.kt on
/// Android. Once a day it reads the small manifest of the public
/// onebrowser-lists repo, takes the remote switches from it (RemoteSwitches)
/// and downloads only the files that changed. The Windows app uses the
/// Android block lists (same format) and the shared common/ files such as
/// common/phishing.bin. Each file is checked against its SHA-256 before it
/// replaces the old one; until the first update, the lists bundled in the
/// app are used (there is no bundled phishing list).
/// </summary>
public sealed partial class ListUpdater(string folder, HttpClient http, string baseUrl = ListUpdater.DefaultBase, RemoteSwitches? switches = null)
{
    public const string DefaultBase = "https://raw.githubusercontent.com/ismailahmedmv/onebrowser-lists/main/v1/";
    public static readonly TimeSpan Interval = TimeSpan.FromDays(1);
    private static readonly string[] Wanted = ["android/", "common/"];
    public const string PhishingFile = "common/phishing.bin";

    /// <summary>Where a manifest name is kept: android/ files flat (where Blocker looks), common/ files in common\.</summary>
    public static string LocalPath(string folder, string name) => name.StartsWith("android/", StringComparison.Ordinal)
        ? Path.Combine(folder, name["android/".Length..])
        : Path.Combine(folder, name.Replace('/', Path.DirectorySeparatorChar));

    private string StampPath => Path.Combine(folder, ".updated");

    public DateTimeOffset LastUpdate =>
        File.Exists(StampPath) && long.TryParse(File.ReadAllText(StampPath), out var t) ? DateTimeOffset.FromUnixTimeSeconds(t) : DateTimeOffset.MinValue;

    /// <summary>Checks for new lists if the last check was a day or more ago. Returns true if any file changed.</summary>
    public async Task<bool> UpdateIfDueAsync(DateTimeOffset? now = null, CancellationToken cancel = default)
    {
        var at = now ?? DateTimeOffset.UtcNow;
        if (at - LastUpdate < Interval) return false;
        try
        {
            return await UpdateAsync(cancel);
        }
        catch (Exception e) when (e is HttpRequestException or IOException or InvalidDataException or System.Text.Json.JsonException or TaskCanceledException)
        {
            return false;
        }
    }

    public async Task<bool> UpdateAsync(CancellationToken cancel = default)
    {
        var manifest = JsonNode.Parse(await http.GetStringAsync(baseUrl + "manifest.json", cancel)) as JsonObject
            ?? throw new InvalidDataException("bad manifest");
        if ((int?)manifest["format"] != 1) return false;
        if (manifest["files"] is not JsonObject files) return false;
        Directory.CreateDirectory(folder);
        if (switches != null)
        {
            var remote = new Dictionary<string, bool>();
            if (manifest["switches"] is JsonObject list)
                foreach (var (key, value) in list)
                    remote[key] = value is JsonValue v && v.TryGetValue<bool>(out var on) ? on : true;
            switches.Save(remote);
        }
        // Every changed file is fetched and checked first, then all are put in
        // place together, so the app never mixes old and new lists.
        var staged = new List<(string Temp, string Local)>();
        foreach (var (name, info) in files)
        {
            if (!Wanted.Any(name.StartsWith) || !IsSafe(name)) continue;
            var expected = (string?)info?["sha256"];
            if (expected == null) continue;
            var local = LocalPath(folder, name);
            if (File.Exists(local) && Sha256(await File.ReadAllBytesAsync(local, cancel)) == expected) continue;
            var bytes = await http.GetByteArrayAsync(baseUrl + name, cancel);
            if (Sha256(bytes) != expected) throw new InvalidDataException(name + " arrived damaged");
            Directory.CreateDirectory(Path.GetDirectoryName(local)!);
            var temp = local + ".download";
            await File.WriteAllBytesAsync(temp, bytes, cancel);
            staged.Add((temp, local));
        }
        foreach (var (temp, local) in staged) File.Move(temp, local, overwrite: true);
        var changed = staged.Count > 0;
        await File.WriteAllTextAsync(StampPath, DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(), cancel);
        return changed;
    }

    public static string Sha256(byte[] data) => Convert.ToHexString(SHA256.HashData(data)).ToLowerInvariant();

    /// <summary>Only simple relative names, so a bad manifest can't write outside the folder.</summary>
    public static bool IsSafe(string name) => SafeName().IsMatch(name) && !name.Contains("..");

    [GeneratedRegex("^[a-z]+/[A-Za-z0-9._-]+$")]
    private static partial Regex SafeName();
}
