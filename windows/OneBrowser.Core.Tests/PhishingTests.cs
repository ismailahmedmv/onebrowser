using System.Buffers.Binary;
using System.Net;
using System.Text;
using OneBrowser.Core.Blocking;

namespace OneBrowser.Core.Tests;

[TestClass]
public sealed class PhishingTests
{
    /// <summary>Builds a list file the way onebrowser-lists/tools/build_phishing.py does: sorted big-endian 8-byte prefixes.</summary>
    internal static byte[] ListFile(params string[] hosts)
    {
        var hashes = hosts.Select(PhishingList.Hash).Order().ToArray();
        var bytes = new byte[hashes.Length * 8];
        for (var i = 0; i < hashes.Length; i++) BinaryPrimitives.WriteUInt64BigEndian(bytes.AsSpan(i * 8), hashes[i]);
        return bytes;
    }

    [TestMethod]
    public void MatchesHostAndDomainsAbove()
    {
        var list = new PhishingList(ListFile("bad.example", "evil.test", "zzz.example"));
        Assert.AreEqual(3, list.Count);
        Assert.IsTrue(list.Contains("bad.example"));
        Assert.IsTrue(list.Contains("WWW.Bad.Example"));
        Assert.IsTrue(list.Contains("login.bad.example"));
        Assert.IsTrue(list.Contains("evil.test."));
        Assert.IsFalse(list.Contains("example"));
        Assert.IsFalse(list.Contains("good.example"));
        Assert.IsFalse(list.Contains("notbad.example"));
    }

    [TestMethod]
    public void BadFilesGiveAnEmptyList()
    {
        Assert.IsFalse(new PhishingList([1, 2, 3]).Contains("bad.example"));
        Assert.AreEqual(0, new PhishingList(null).Count);
        Assert.AreEqual(0, PhishingList.Load(Directory.CreateTempSubdirectory().FullName).Count);
    }

    [TestMethod]
    public void HashMatchesThePythonBuilder()
    {
        // int.from_bytes(hashlib.sha256(b"example.com").digest()[:8], "big")
        Assert.AreEqual(0xa379a6f6eeafb9a5UL, PhishingList.Hash("example.com"));
    }

    [TestMethod]
    public void SwitchesDefaultOnAndPersist()
    {
        var path = Path.Combine(Directory.CreateTempSubdirectory().FullName, "switches.json");
        var switches = new RemoteSwitches(path);
        Assert.IsTrue(switches.IsOn(RemoteSwitches.PhishingWarnings));
        switches.Save(new Dictionary<string, bool> { [RemoteSwitches.PhishingWarnings] = false, ["youtube"] = true });
        Assert.IsFalse(switches.IsOn(RemoteSwitches.PhishingWarnings));
        Assert.IsTrue(switches.IsOn("youtube"));
        Assert.IsFalse(new RemoteSwitches(path).IsOn(RemoteSwitches.PhishingWarnings));
        switches.Save(new Dictionary<string, bool>());
        Assert.IsTrue(new RemoteSwitches(path).IsOn(RemoteSwitches.PhishingWarnings));
    }

    private sealed class FakeServer(Dictionary<string, byte[]> files) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel) =>
            Task.FromResult(files.TryGetValue(request.RequestUri!.AbsolutePath.TrimStart('/'), out var body)
                ? new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(body) }
                : new HttpResponseMessage(HttpStatusCode.NotFound));
    }

    [TestMethod]
    public async Task UpdaterFetchesThePhishingListAndSwitches()
    {
        var phishing = ListFile("bad.example");
        var manifest = "{\"built\":\"2027-01-01T00:00:00Z\",\"format\":1,\"switches\":{\"phishingWarnings\":false,\"youtube\":true}," +
            "\"files\":{\"common/phishing.bin\":{\"sha256\":\"" + ListUpdater.Sha256(phishing) + "\"}}}";
        var server = new FakeServer(new()
        {
            ["v1/manifest.signed"] = TestSigner.Signed(manifest),
            ["v1/common/phishing.bin"] = phishing,
        });
        var folder = Directory.CreateTempSubdirectory().FullName;
        var switches = new RemoteSwitches(Path.Combine(folder, "switches.json"));
        var updater = new ListUpdater(folder, new HttpClient(server), "https://lists.example/v1/", switches, TestSigner.Keys);
        Assert.IsTrue(await updater.UpdateIfDueAsync());
        Assert.IsTrue(PhishingList.Load(folder).Contains("www.bad.example"));
        Assert.IsFalse(switches.IsOn(RemoteSwitches.PhishingWarnings));
        Assert.IsTrue(switches.IsOn("youtube"));
        // Daily now, not weekly.
        Assert.IsFalse(await updater.UpdateIfDueAsync(DateTimeOffset.UtcNow.AddHours(23)));
        Assert.IsFalse(await updater.UpdateIfDueAsync(DateTimeOffset.UtcNow.AddHours(25))); // checked; nothing changed
    }
}

[TestClass]
public sealed class ListSetTests
{
    [TestMethod]
    public void BadUpdatedListsFallBackToTheBundledSet()
    {
        var bundled = Directory.CreateTempSubdirectory().FullName;
        var updated = Directory.CreateTempSubdirectory().FullName;
        File.WriteAllText(Path.Combine(bundled, Blocker.FiltersFile), "D\tbundled.example\n");
        File.WriteAllText(Path.Combine(updated, Blocker.FiltersFile), "not a rule\n");
        var blocker = new Blocker();
        blocker.Load(bundled, updated);
        Assert.IsTrue(blocker.IsListed("bundled.example"));

        File.WriteAllText(Path.Combine(updated, Blocker.FiltersFile), "D\tnewer.example\n");
        blocker.Load(bundled, updated);
        Assert.IsTrue(blocker.IsListed("newer.example"));
        Assert.IsFalse(blocker.IsListed("bundled.example"), "a whole set, not a mix");
    }

    private sealed class Server(Dictionary<string, byte[]> files) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel) =>
            Task.FromResult(files.TryGetValue(request.RequestUri!.AbsolutePath.TrimStart('/'), out var body)
                ? new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(body) }
                : new HttpResponseMessage(HttpStatusCode.NotFound));
    }

    [TestMethod]
    public async Task AFailedFileLeavesTheOldSetInPlace()
    {
        var folder = Directory.CreateTempSubdirectory().FullName;
        File.WriteAllText(Path.Combine(folder, "filters.txt"), "old filters");
        File.WriteAllText(Path.Combine(folder, "cosmetic.txt"), "old cosmetic");
        var filters = Encoding.UTF8.GetBytes("new filters");
        var manifest = "{\"built\":\"2027-01-01T00:00:00Z\",\"format\":1,\"files\":{" +
            "\"android/filters.txt\":{\"sha256\":\"" + ListUpdater.Sha256(filters) + "\"}," +
            "\"android/cosmetic.txt\":{\"sha256\":\"" + new string('0', 64) + "\"}}}";
        var server = new Server(new()
        {
            ["v1/manifest.signed"] = TestSigner.Signed(manifest),
            ["v1/android/filters.txt"] = filters,
            ["v1/android/cosmetic.txt"] = Encoding.UTF8.GetBytes("damaged"),
        });
        var updater = new ListUpdater(folder, new HttpClient(server), "https://lists.example/v1/", keys: TestSigner.Keys);
        Assert.IsFalse(await updater.UpdateIfDueAsync());
        Assert.AreEqual("old filters", File.ReadAllText(Path.Combine(folder, "filters.txt")));
        Assert.AreEqual("old cosmetic", File.ReadAllText(Path.Combine(folder, "cosmetic.txt")));
    }
}
