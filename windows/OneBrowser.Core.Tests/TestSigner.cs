using System.Security.Cryptography;
using System.Text;

namespace OneBrowser.Core.Tests;

/// <summary>Signs test manifests the way the lists job does (manifest.signed).</summary>
internal static class TestSigner
{
    private static readonly ECDsa Key = ECDsa.Create(ECCurve.NamedCurves.nistP256);

    public static IReadOnlyList<byte[]> Keys { get; } = [Key.ExportSubjectPublicKeyInfo()];

    public static byte[] Signed(string json, ECDsa? key = null)
    {
        var data = Encoding.UTF8.GetBytes(json);
        var signature = (key ?? Key).SignData(data, HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence);
        return [.. Encoding.ASCII.GetBytes(Convert.ToBase64String(signature) + "\n"), .. data];
    }
}
