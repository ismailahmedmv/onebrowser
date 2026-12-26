using System.Net;
using System.Text;
using OneBrowser.Core.Blocking;

namespace OneBrowser.Core.Tests;

[TestClass]
public sealed class ListUpdaterTests
{
    private sealed class FakeServer(Dictionary<string, byte[]> files) : HttpMessageHandler
    {
        public List<string> Asked { get; } = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
        {
            var path = request.RequestUri!.AbsolutePath.TrimStart('/');
            Asked.Add(path);
            return Task.FromResult(files.TryGetValue(path, out var body)
                ? new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(body) }
                : new HttpResponseMessage(HttpStatusCode.NotFound));
        }
    }

    private static (FakeServer, string) Server(string filters, string? claimedHash = null)
    {
        var bytes = Encoding.UTF8.GetBytes(filters);
        var hash = claimedHash ?? ListUpdater.Sha256(bytes);
        var manifest = "{\"built\":\"2027-01-01T00:00:00Z\",\"format\":1,\"files\":{" +
            "\"android/filters.txt\":{\"sha256\":\"" + hash + "\"}," +
            "\"ios/rules-network-1.json\":{\"sha256\":\"00\"}," +
            "\"android/../evil.txt\":{\"sha256\":\"00\"}}}";
        var server = new FakeServer(new()
        {
            ["v1/manifest.signed"] = TestSigner.Signed(manifest),
            ["v1/android/filters.txt"] = bytes,
        });
        return (server, Directory.CreateTempSubdirectory().FullName);
    }

    [TestMethod]
    public async Task DownloadsChangedAndroidFilesOnly()
    {
        var (server, folder) = Server("D\tfresh.example\n");
        var updater = new ListUpdater(folder, new HttpClient(server), "https://lists.example/v1/", keys: TestSigner.Keys);
        Assert.IsTrue(await updater.UpdateIfDueAsync());
        Assert.AreEqual("D\tfresh.example\n", File.ReadAllText(Path.Combine(folder, "filters.txt")));
        CollectionAssert.DoesNotContain(server.Asked, "v1/ios/rules-network-1.json");
        Assert.IsFalse(File.Exists(Path.Combine(folder, "..", "evil.txt")));

        // Not due again for a day, and nothing changed if forced.
        Assert.IsFalse(await updater.UpdateIfDueAsync());
        Assert.IsFalse(await updater.UpdateAsync());
        var blocker = new Blocker();
        blocker.Load(Directory.CreateTempSubdirectory().FullName, folder);
        Assert.IsTrue(blocker.IsListed("ads.fresh.example"));
    }

    [TestMethod]
    public async Task DamagedFilesAreRejected()
    {
        var (server, folder) = Server("D\tfresh.example\n", claimedHash: new string('a', 64));
        var updater = new ListUpdater(folder, new HttpClient(server), "https://lists.example/v1/", keys: TestSigner.Keys);
        Assert.IsFalse(await updater.UpdateIfDueAsync());
        Assert.IsFalse(File.Exists(Path.Combine(folder, "filters.txt")));
    }
}

[TestClass]
public sealed class SignedListTests
{
    [TestMethod]
    public void ListsFromBeforeSigningAreDeleted()
    {
        var folder = Directory.CreateTempSubdirectory().FullName;
        Directory.CreateDirectory(Path.Combine(folder, "common"));
        File.WriteAllText(Path.Combine(folder, "common", "phishing.bin"), "old");
        File.WriteAllText(Path.Combine(folder, "switches.json"), "{}");
        Assert.IsTrue(ListUpdater.DiscardUnsigned(folder));
        Assert.IsFalse(Directory.Exists(folder));

        var signed = Directory.CreateTempSubdirectory().FullName;
        File.WriteAllText(Path.Combine(signed, ".built"), "2026-12-26T00:00:00Z");
        File.WriteAllText(Path.Combine(signed, "switches.json"), "{}");
        Assert.IsFalse(ListUpdater.DiscardUnsigned(signed));
        Assert.IsTrue(File.Exists(Path.Combine(signed, "switches.json")), "signed lists stay");
        Assert.IsFalse(ListUpdater.DiscardUnsigned(Path.Combine(signed, "missing")));
    }

    private sealed class Files(Dictionary<string, byte[]> files) : HttpMessageHandler
    {
        public int Asked { get; private set; }
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
        {
            Asked++;
            return Task.FromResult(files.TryGetValue(request.RequestUri!.AbsolutePath.TrimStart('/'), out var body)
                ? new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(body) }
                : new HttpResponseMessage(HttpStatusCode.NotFound));
        }
    }

    private static string Manifest(string built, byte[] filters) =>
        "{\"built\":\"" + built + "\",\"format\":1,\"files\":{\"android/filters.txt\":{\"sha256\":\"" + ListUpdater.Sha256(filters) + "\"}}}";

    private static string RepoFile(string relative)
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir != null; dir = dir.Parent)
        {
            var path = Path.Combine(dir.FullName, relative);
            if (File.Exists(path)) return path;
        }
        throw new FileNotFoundException(relative);
    }

    [TestMethod]
    public void TheSharedTestSampleVerifies()
    {
        var keys = ListUpdater.LoadKeys(RepoFile("tools/testdata/list-test-key.txt"));
        Assert.HasCount(1, keys, "comments are skipped");
        var json = ListUpdater.Verified(File.ReadAllBytes(RepoFile("tools/testdata/manifest.signed")), keys);
        Assert.IsNotNull(json);
        StringAssert.Contains(Encoding.UTF8.GetString(json), "\"built\"");
        Assert.IsNull(ListUpdater.Verified(File.ReadAllBytes(RepoFile("tools/testdata/manifest.signed")), TestSigner.Keys), "another key");
        // The app's own key file parses (it may still be empty).
        _ = ListUpdater.LoadKeys(RepoFile("lists/list-keys.txt"));
    }

    [TestMethod]
    public async Task WithoutKeysNothingIsDownloaded()
    {
        var filters = Encoding.UTF8.GetBytes("D\tfresh.example\n");
        var server = new Files(new() { ["v1/manifest.signed"] = TestSigner.Signed(Manifest("2027-01-01T00:00:00Z", filters)), ["v1/android/filters.txt"] = filters });
        var folder = Directory.CreateTempSubdirectory().FullName;
        Assert.IsFalse(await new ListUpdater(folder, new HttpClient(server), "https://lists.example/v1/").UpdateIfDueAsync());
        Assert.AreEqual(0, server.Asked);
    }

    [TestMethod]
    public async Task ChangedOrForeignManifestsAreRefused()
    {
        var filters = Encoding.UTF8.GetBytes("D\tfresh.example\n");
        var signed = TestSigner.Signed(Manifest("2027-01-01T00:00:00Z", filters));
        var tampered = (byte[])signed.Clone();
        tampered[^3] ^= 1;
        using var stranger = System.Security.Cryptography.ECDsa.Create(System.Security.Cryptography.ECCurve.NamedCurves.nistP256);
        foreach (var body in new[] { tampered, TestSigner.Signed(Manifest("2027-01-01T00:00:00Z", filters), stranger), Encoding.UTF8.GetBytes(Manifest("2027-01-01T00:00:00Z", filters)) })
        {
            var folder = Directory.CreateTempSubdirectory().FullName;
            var server = new Files(new() { ["v1/manifest.signed"] = body, ["v1/android/filters.txt"] = filters });
            Assert.IsFalse(await new ListUpdater(folder, new HttpClient(server), "https://lists.example/v1/", keys: TestSigner.Keys).UpdateIfDueAsync());
            Assert.IsFalse(File.Exists(Path.Combine(folder, "filters.txt")));
        }
    }

    [TestMethod]
    public async Task AnOlderManifestIsNotTakenBack()
    {
        var folder = Directory.CreateTempSubdirectory().FullName;
        var newer = Encoding.UTF8.GetBytes("D\tnewer.example\n");
        var older = Encoding.UTF8.GetBytes("D\tolder.example\n");
        var first = new Files(new() { ["v1/manifest.signed"] = TestSigner.Signed(Manifest("2027-02-01T00:00:00Z", newer)), ["v1/android/filters.txt"] = newer });
        Assert.IsTrue(await new ListUpdater(folder, new HttpClient(first), "https://lists.example/v1/", keys: TestSigner.Keys).UpdateAsync());
        var replay = new Files(new() { ["v1/manifest.signed"] = TestSigner.Signed(Manifest("2027-01-01T00:00:00Z", older)), ["v1/android/filters.txt"] = older });
        Assert.IsFalse(await new ListUpdater(folder, new HttpClient(replay), "https://lists.example/v1/", keys: TestSigner.Keys).UpdateIfDueAsync(DateTimeOffset.UtcNow.AddDays(2)));
        Assert.AreEqual("D\tnewer.example\n", File.ReadAllText(Path.Combine(folder, "filters.txt")));
    }
}
