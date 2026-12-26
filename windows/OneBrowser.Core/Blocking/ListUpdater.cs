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
///
/// The manifest is signed (manifest.signed: a base64 ECDSA P-256 signature on
/// the first line, the manifest JSON after it) with a key from
/// lists/list-keys.txt, so a changed or replayed list can't be slipped in:
/// only a manifest at least as new as the last one accepted is used. With no
/// keys, nothing is downloaded and the bundled lists stay.
/// </summary>
public sealed partial class ListUpdater(string folder, HttpClient http, string baseUrl = ListUpdater.DefaultBase,
    RemoteSwitches? switches = null, IReadOnlyList<byte[]>? keys = null)
{
    /// <summary>A branch holding only the built files, so the scheduled job never rewrites main.</summary>
    public const string DefaultBase = "https://raw.githubusercontent.com/ismailahmedmv/onebrowser-lists/published/v1/";
    public const string KeysFile = "list-keys.txt";
    private readonly IReadOnlyList<byte[]> _keys = keys ?? [];
    public static readonly TimeSpan Interval = TimeSpan.FromDays(1);
    private static readonly string[] Wanted = ["android/", "common/"];
    public const string PhishingFile = "common/phishing.bin";

    /// <summary>Where a manifest name is kept: android/ files flat (where Blocker looks), common/ files in common\.</summary>
    public static string LocalPath(string folder, string name) => name.StartsWith("android/", StringComparison.Ordinal)
        ? Path.Combine(folder, name["android/".Length..])
        : Path.Combine(folder, name.Replace('/', Path.DirectorySeparatorChar));

    private string StampPath => Path.Combine(folder, ".updated");
    private string BuiltPath => Path.Combine(folder, ".built");

    /// <summary>
    /// Lists downloaded by a version from before signed lists have no ".built"
    /// stamp, so nothing shows a signed manifest put them there: delete them
    /// (switches and phishing list included) and use the bundled ones until
    /// the next signed update. Returns true if something was deleted.
    /// </summary>
    public static bool DiscardUnsigned(string folder)
    {
        if (!Directory.Exists(folder) || File.Exists(Path.Combine(folder, ".built"))) return false;
        if (!Directory.EnumerateFileSystemEntries(folder).Any()) return false;
        try
        {
            Directory.Delete(folder, recursive: true);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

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
        catch (Exception e) when (e is HttpRequestException or IOException or InvalidDataException or System.Text.Json.JsonException or TaskCanceledException or FormatException)
        {
            return false;
        }
    }

    public async Task<bool> UpdateAsync(CancellationToken cancel = default)
    {
        if (_keys.Count == 0) return false;
        var signed = await http.GetByteArrayAsync(baseUrl + "manifest.signed", cancel);
        var json = Verified(signed, _keys) ?? throw new InvalidDataException("the list manifest isn't signed by a known key");
        var manifest = JsonNode.Parse(json) as JsonObject ?? throw new InvalidDataException("bad manifest");
        if ((int?)manifest["format"] != 1) return false;
        if (!DateTimeOffset.TryParse((string?)manifest["built"], System.Globalization.CultureInfo.InvariantCulture,
                System.Globalization.DateTimeStyles.AssumeUniversal, out var built))
            throw new InvalidDataException("the list manifest has no date");
        if (built < LastBuilt) throw new InvalidDataException("the list manifest is older than the one already used");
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
        await File.WriteAllTextAsync(BuiltPath, built.ToUnixTimeSeconds().ToString(), cancel);
        await File.WriteAllTextAsync(StampPath, DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(), cancel);
        return changed;
    }

    /// <summary>The "built" time of the newest manifest accepted so far.</summary>
    private DateTimeOffset LastBuilt =>
        File.Exists(BuiltPath) && long.TryParse(File.ReadAllText(BuiltPath), out var t) ? DateTimeOffset.FromUnixTimeSeconds(t) : DateTimeOffset.MinValue;

    /// <summary>
    /// The manifest JSON if its signature (first line, base64 DER) is from one
    /// of the keys, else null. The JSON is everything after the first newline,
    /// byte for byte.
    /// </summary>
    public static byte[]? Verified(byte[] signed, IReadOnlyList<byte[]> keys)
    {
        var newline = Array.IndexOf(signed, (byte)'\n');
        if (newline <= 0) return null;
        byte[] signature;
        try { signature = Convert.FromBase64String(System.Text.Encoding.ASCII.GetString(signed, 0, newline).Trim()); }
        catch (FormatException) { return null; }
        var data = signed[(newline + 1)..];
        foreach (var key in keys)
        {
            try
            {
                using var ecdsa = ECDsa.Create();
                ecdsa.ImportSubjectPublicKeyInfo(key, out _);
                if (ecdsa.VerifyData(data, signature, HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence)) return data;
            }
            catch (CryptographicException)
            {
            }
        }
        return null;
    }

    /// <summary>The keys in a list-keys.txt: base64 SubjectPublicKeyInfo, one a line, # for comments.</summary>
    public static IReadOnlyList<byte[]> ParseKeys(string text)
    {
        var keys = new List<byte[]>();
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.Trim();
            if (line.Length == 0 || line.StartsWith('#')) continue;
            try { keys.Add(Convert.FromBase64String(line)); }
            catch (FormatException) { }
        }
        return keys;
    }

    /// <summary>The keys shipped with the app, or none if the file is missing.</summary>
    public static IReadOnlyList<byte[]> LoadKeys(string path)
    {
        try { return File.Exists(path) ? ParseKeys(File.ReadAllText(path)) : []; }
        catch (IOException) { return []; }
    }

    public static string Sha256(byte[] data) => Convert.ToHexString(SHA256.HashData(data)).ToLowerInvariant();

    /// <summary>Only simple relative names, so a bad manifest can't write outside the folder.</summary>
    public static bool IsSafe(string name) => SafeName().IsMatch(name) && !name.Contains("..");

    [GeneratedRegex("^[a-z]+/[A-Za-z0-9._-]+$")]
    private static partial Regex SafeName();
}
