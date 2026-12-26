using System.Runtime.InteropServices;
using OneBrowser.Core.Network;

namespace OneBrowser;

/// <summary>
/// Encrypts the country profiles (they hold passwords and keys) with Windows
/// DPAPI, tied to this Windows account, so another account or a copied file
/// can't read them. Calls crypt32 directly, so no extra package is needed.
/// </summary>
public sealed partial class DpapiSealer : ISealer
{
    private static readonly byte[] Entropy = "One Browser country profiles"u8.ToArray();

    public byte[] Seal(byte[] plain) => Run(plain, protect: true)
        ?? throw new InvalidOperationException("Windows couldn't encrypt the profiles.");

    public byte[]? Open(byte[] sealedData) => Run(sealedData, protect: false);

    [StructLayout(LayoutKind.Sequential)]
    private struct Blob
    {
        public int Size;
        public IntPtr Data;
    }

    private const int UiForbidden = 0x1;

    [LibraryImport("crypt32.dll", EntryPoint = "CryptProtectData", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CryptProtectData(ref Blob input, string? description, ref Blob entropy, IntPtr reserved, IntPtr prompt, int flags, out Blob output);

    [LibraryImport("crypt32.dll", EntryPoint = "CryptUnprotectData", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CryptUnprotectData(ref Blob input, IntPtr description, ref Blob entropy, IntPtr reserved, IntPtr prompt, int flags, out Blob output);

    [LibraryImport("kernel32.dll")]
    private static partial IntPtr LocalFree(IntPtr mem);

    private static byte[]? Run(byte[] data, bool protect)
    {
        var input = Pin(data, out var inputHandle);
        var entropy = Pin(Entropy, out var entropyHandle);
        try
        {
            Blob output;
            var ok = protect
                ? CryptProtectData(ref input, null, ref entropy, IntPtr.Zero, IntPtr.Zero, UiForbidden, out output)
                : CryptUnprotectData(ref input, IntPtr.Zero, ref entropy, IntPtr.Zero, IntPtr.Zero, UiForbidden, out output);
            if (!ok) return null;
            try
            {
                var result = new byte[output.Size];
                Marshal.Copy(output.Data, result, 0, output.Size);
                return result;
            }
            finally
            {
                LocalFree(output.Data);
            }
        }
        finally
        {
            inputHandle.Free();
            entropyHandle.Free();
        }
    }

    private static Blob Pin(byte[] data, out GCHandle handle)
    {
        handle = GCHandle.Alloc(data, GCHandleType.Pinned);
        return new Blob { Size = data.Length, Data = handle.AddrOfPinnedObject() };
    }
}
