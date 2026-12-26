using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;

namespace OneBrowser.Core.Blocking;

/// <summary>
/// Known phishing and malware hosts, as sorted 8-byte SHA-256 prefixes
/// (see onebrowser-lists/tools/build_phishing.py), like PhishingList in
/// Lists.kt on Android. Safe to read from any thread.
/// </summary>
public sealed class PhishingList
{
    public static readonly PhishingList Empty = new(null);

    private readonly ulong[] _hashes;

    public PhishingList(byte[]? bytes)
    {
        if (bytes == null || bytes.Length % 8 != 0) { _hashes = []; return; }
        _hashes = new ulong[bytes.Length / 8];
        for (var i = 0; i < _hashes.Length; i++) _hashes[i] = BinaryPrimitives.ReadUInt64BigEndian(bytes.AsSpan(i * 8, 8));
    }

    public int Count => _hashes.Length;

    /// <summary>The list in a folder that ListUpdater fills, or an empty list.</summary>
    public static PhishingList Load(string folder)
    {
        try
        {
            var path = ListUpdater.LocalPath(folder, ListUpdater.PhishingFile);
            return File.Exists(path) ? new PhishingList(File.ReadAllBytes(path)) : Empty;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return Empty;
        }
    }

    /// <summary>True if the host or any domain above it is on the list.</summary>
    public bool Contains(string host)
    {
        if (_hashes.Length == 0) return false;
        var name = host.ToLowerInvariant().TrimEnd('.');
        if (name.StartsWith("www.", StringComparison.Ordinal)) name = name[4..];
        var parts = name.Split('.');
        for (var start = 0; parts.Length - start >= 2; start++)
            if (Array.BinarySearch(_hashes, Hash(string.Join('.', parts, start, parts.Length - start))) >= 0) return true;
        return false;
    }

    public static ulong Hash(string host) =>
        BinaryPrimitives.ReadUInt64BigEndian(SHA256.HashData(Encoding.UTF8.GetBytes(host)));
}
