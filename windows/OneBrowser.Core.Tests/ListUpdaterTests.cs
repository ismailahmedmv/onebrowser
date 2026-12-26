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
        var manifest = "{\"format\":1,\"files\":{" +
            "\"android/filters.txt\":{\"sha256\":\"" + hash + "\"}," +
            "\"ios/rules-network-1.json\":{\"sha256\":\"00\"}," +
            "\"android/../evil.txt\":{\"sha256\":\"00\"}}}";
        var server = new FakeServer(new()
        {
            ["v1/manifest.json"] = Encoding.UTF8.GetBytes(manifest),
            ["v1/android/filters.txt"] = bytes,
        });
        return (server, Directory.CreateTempSubdirectory().FullName);
    }

    [TestMethod]
    public async Task DownloadsChangedAndroidFilesOnly()
    {
        var (server, folder) = Server("D\tfresh.example\n");
        var updater = new ListUpdater(folder, new HttpClient(server), "https://lists.example/v1/");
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
        var updater = new ListUpdater(folder, new HttpClient(server), "https://lists.example/v1/");
        Assert.IsFalse(await updater.UpdateIfDueAsync());
        Assert.IsFalse(File.Exists(Path.Combine(folder, "filters.txt")));
    }
}
